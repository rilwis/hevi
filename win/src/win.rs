//! The Windows side: tray icon, Right Ctrl hotkey, microphone, HTTPS, clipboard paste, key storage.
//! One UI thread owns all state; only network calls and beeps run on other threads.

use crate::logic::{self, Action, Hotkey};
use crate::{local, model, shell, updater};
use std::cell::RefCell;
use std::mem::{size_of, zeroed};
use std::ptr::{addr_of, copy_nonoverlapping, null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};
use std::thread;
use std::time::Instant;
use windows_sys::core::w;
use windows_sys::Win32::Foundation::*;
use windows_sys::Win32::Media::Audio::*;
use windows_sys::Win32::Networking::WinHttp::*;
use windows_sys::Win32::Security::Credentials::*;
use windows_sys::Win32::System::DataExchange::*;
use windows_sys::Win32::System::Diagnostics::Debug::{Beep, MessageBeep};
use windows_sys::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress, LoadLibraryW};
use windows_sys::Win32::System::Memory::*;
use windows_sys::Win32::System::Threading::*;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::*;
use windows_sys::Win32::UI::Input::*;
use windows_sys::Win32::UI::Shell::*;
use windows_sys::Win32::UI::WindowsAndMessaging::*;

const WM_TRAY: u32 = WM_APP + 1;
const WM_RESULT: u32 = WM_APP + 2; // lparam: Box<Result<String, String>>
const WM_ASK_KEY: u32 = WM_APP + 3;
const WM_UPDATED: u32 = WM_APP + 4; // lparam: Box<Result<(), String>>
const WM_CHOOSE: u32 = WM_APP + 5;
const WM_USE_LOCAL: u32 = WM_APP + 6;
const WIM_DATA: u32 = 0x3C0;
const TIMER_RESTORE: usize = 1;
const TIMER_MINUTE: usize = 2;
const CF_TEXT_UTF16: u32 = 13;
const CMD_RETRY: usize = 1;
const CMD_KEY: usize = 2;
const CMD_QUIT: usize = 3;
const CMD_ABOUT: usize = 4;
const CMD_UPDATE: usize = 5;
const CMD_LOCAL: usize = 6;
const CMD_CLOUD: usize = 7;
const CMD_REMOVE_MODEL: usize = 8;
// Resource ids, see build.rs
const ICON_READY: usize = 2;
const ICON_RECORDING: usize = 3;
const ICON_BUSY: usize = 4;
const ICON_ERROR: usize = 5;
const KEY_DIALOG: usize = 10;
const KEY_FIELD: i32 = 100;

/// Where speech becomes text. A failure never switches it: a user who chose this computer must not have their voice sent away.
#[derive(PartialEq, Clone, Copy)]
enum Engine { Local = 1, Cloud = 2 }

/// None until the user chooses. People who saved a key before there was a choice stay on the cloud.
fn engine() -> Option<Engine> {
    match shell::load(windows::core::w!("Engine")) {
        Some(1) => Some(Engine::Local),
        Some(2) => Some(Engine::Cloud),
        _ => read_key().map(|_| Engine::Cloud),
    }
}

fn set_engine(engine: Engine) { shell::save(windows::core::w!("Engine"), engine as u32); }

struct App {
    hwnd: HWND,
    hotkey: Hotkey,
    held: bool,
    recorder: Option<Recorder>,
    last_wav: Option<Arc<Vec<u8>>>,
    target: HWND, // window the last recording was meant for
    pending: usize,
    error: Option<String>,
    clipboard: Option<SavedClipboard>,
    single: HANDLE, // mutex that keeps a second copy from starting
    last_used: Instant,
    updating: bool,
}

struct SavedClipboard { formats: Vec<(u32, Vec<u8>)>, sequence: u32 }

thread_local!(static APP: RefCell<Option<App>> = const { RefCell::new(None) });

/// Never call anything that runs a message loop (menu, dialog, message box) inside `f`.
fn with<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> {
    APP.with(|a| a.try_borrow_mut().ok()?.as_mut().map(f))
}

/// Runs a menu or dialog, one at a time. An update waits until it is closed.
static MODAL: AtomicBool = AtomicBool::new(false);
fn modal(f: impl FnOnce()) {
    if MODAL.swap(true, Ordering::Relaxed) { return; }
    f();
    MODAL.store(false, Ordering::Relaxed);
}

fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain([0]).collect() }

pub fn run() {
    let background = std::env::args_os().any(|a| a == updater::BACKGROUND);
    unsafe {
        // A second copy would paste everything twice.
        let single = CreateMutexW(null(), 0, w!("Local\\HeviSingleInstance"));
        if GetLastError() == ERROR_ALREADY_EXISTS {
            if !background { MessageBoxW(null_mut(), w!("Hevi is already running. Look for the microphone in the notification area, at the bottom right of the screen."), w!("Hevi"), MB_ICONINFORMATION); }
            return;
        }
        updater::clean_up();
        // Hevi has no window, so Windows may slow it down to save power, and speech would take longer.
        let full_speed = PROCESS_POWER_THROTTLING_STATE { Version: PROCESS_POWER_THROTTLING_CURRENT_VERSION, ControlMask: PROCESS_POWER_THROTTLING_EXECUTION_SPEED, StateMask: 0 };
        SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &full_speed as *const _ as *const _, size_of::<PROCESS_POWER_THROTTLING_STATE>() as u32);
        // SetPreferredAppMode(AllowDark) has no name, but the menu needs it to follow the dark theme.
        if let Some(allow_dark) = GetProcAddress(LoadLibraryW(w!("uxtheme.dll")), 135 as *const u8) {
            let allow_dark: unsafe extern "system" fn(i32) -> i32 = std::mem::transmute(allow_dark);
            allow_dark(1);
        }
        let instance = GetModuleHandleW(null());
        let mut class: WNDCLASSW = zeroed();
        class.lpfnWndProc = Some(wndproc);
        class.hInstance = instance;
        class.lpszClassName = w!("Hevi");
        RegisterClassW(&class);
        // A hidden top-level window, not a message-only one: those don't get the TaskbarCreated broadcast.
        let hwnd = CreateWindowExW(0, w!("Hevi"), w!("Hevi"), 0, 0, 0, 0, 0, null_mut(), null_mut(), instance, null());
        // Raw input sees keys while other apps are focused, and unlike a keyboard hook it cannot slow down typing.
        let keyboard = RAWINPUTDEVICE { usUsagePage: 1, usUsage: 6, dwFlags: RIDEV_INPUTSINK, hwndTarget: hwnd };
        if hwnd.is_null() || RegisterRawInputDevices(&keyboard, 1, size_of::<RAWINPUTDEVICE>() as u32) == 0 {
            MessageBoxW(null_mut(), w!("Hevi couldn’t start."), w!("Hevi"), MB_ICONERROR);
            return;
        }
        APP.set(Some(App {
            hwnd, hotkey: Hotkey::new(), held: false, recorder: None, last_wav: None, target: null_mut(),
            pending: 0, error: None, clipboard: None, single, last_used: Instant::now(), updating: false,
        }));
        with(|a| a.tray(NIM_ADD));
        // An update restarts the app while nobody is looking: don't open windows then.
        if !background && engine().is_none() { PostMessageW(hwnd, WM_CHOOSE, 0, 0); }

        SetTimer(hwnd, TIMER_MINUTE, if updater::unused_time().as_secs() < 60 { 1000 } else { 60_000 }, None);
        every_minute(hwnd);

        let mut msg: MSG = zeroed();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        // Quitting also installs a new version that is ready.
        let _ = updater::replace_app();
    }
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    static TASKBAR_CREATED: OnceLock<u32> = OnceLock::new();
    match msg {
        WM_INPUT => {
            on_raw_input(lp as HRAWINPUT);
            return DefWindowProcW(hwnd, msg, wp, lp); // required cleanup
        }
        WIM_DATA => { with(|a| if let Some(r) = &mut a.recorder { r.drain(true) }); }
        WM_RESULT => {
            let result = *Box::from_raw(lp as *mut Result<String, String>);
            with(|a| a.on_result(result));
        }
        WM_TIMER if wp == TIMER_RESTORE => {
            KillTimer(hwnd, TIMER_RESTORE);
            with(|a| a.restore_clipboard());
        }
        WM_TIMER if wp == TIMER_MINUTE => every_minute(hwnd),
        WM_UPDATED => {
            let result = *Box::from_raw(lp as *mut Result<(), String>);
            with(|a| a.updating = false);
            match result {
                Ok(()) => restart(hwnd, false),
                Err(e) => update_failed(hwnd, &e),
            }
        }
        WM_COMMAND => command(hwnd, wp & 0xFFFF),
        WM_TRAY if matches!(lp as u32, WM_RBUTTONUP | WM_LBUTTONUP) => show_menu(hwnd),
        WM_ASK_KEY => ask_key(hwnd),
        WM_CHOOSE => choose_engine(hwnd),
        WM_USE_LOCAL => use_local(hwnd),
        WM_DESTROY => {
            with(|a| { a.restore_clipboard(); a.tray(NIM_DELETE) });
            PostQuitMessage(0);
        }
        // Explorer restarted: the tray is empty, add the icon again.
        _ if msg == *TASKBAR_CREATED.get_or_init(|| RegisterWindowMessageW(w!("TaskbarCreated"))) => { with(|a| a.tray(NIM_ADD)); }
        _ => return DefWindowProcW(hwnd, msg, wp, lp),
    }
    0
}

unsafe fn on_raw_input(handle: HRAWINPUT) {
    let mut input: RAWINPUT = zeroed();
    let mut size = size_of::<RAWINPUT>() as u32;
    let read = GetRawInputData(handle, RID_INPUT, &mut input as *mut _ as *mut _, &mut size, size_of::<RAWINPUTHEADER>() as u32);
    // No device: keys typed by software (our own Ctrl+V, Vietnamese input methods).
    if read == u32::MAX || input.header.dwType != RIM_TYPEKEYBOARD || input.header.hDevice.is_null() { return; }
    let key = input.data.keyboard;
    let (up, extended) = (key.Flags as u32 & RI_KEY_BREAK != 0, key.Flags as u32 & RI_KEY_E0 != 0);
    let seconds = GetMessageTime() as u32 as f64 / 1000.0;
    with(|a| {
        let action = if key.VKey == VK_CONTROL && extended {
            if a.held != up { return; } // auto-repeat
            a.held = !up;
            if up { a.hotkey.up(seconds) } else { a.hotkey.down(seconds) }
        } else if !up && key.VKey != 0xFF {
            a.hotkey.other_key()
        } else {
            return;
        };
        match action {
            Action::None => {}
            Action::Start => a.start(),
            Action::Cancel => { a.recorder = None; a.refresh() }
            Action::Finish => a.finish(),
        }
    });
}

impl App {
    fn start(&mut self) {
        self.last_used = Instant::now();
        match Recorder::start(self.hwnd) {
            Ok(r) => {
                self.recorder = Some(r);
                beep(880);
                // Get ready while the user speaks: load the models, or open the TLS connection, which WinHTTP reuses for the upload.
                match engine() {
                    Some(Engine::Local) if model::is_installed() => { thread::spawn(|| local::warm_up(&model::folder())); }
                    Some(Engine::Cloud) => if let Some(key) = read_key() { thread::spawn(move || { let _ = http(logic::host(&key), "HEAD", "/", "", &[]); }); },
                    _ => {}
                }
                self.refresh();
            }
            Err(e) => { self.hotkey.reset(); self.fail(e) }
        }
    }

    fn finish(&mut self) {
        let Some(recorder) = self.recorder.take() else { return };
        let pcm = recorder.stop();
        beep(660);
        if pcm.is_empty() { return self.fail(MIC_ERROR.into()); }
        self.last_wav = Some(Arc::new(logic::wav(&pcm)));
        self.target = unsafe { GetForegroundWindow() };
        self.send();
    }

    fn send(&mut self) {
        let hwnd = self.hwnd as usize;
        let Some(wav) = self.last_wav.clone() else { return };
        let (engine, key) = (engine(), read_key());
        // Nothing is ready: ask, and the recording waits for Retry last recording.
        let ask = match engine {
            None => Some(WM_CHOOSE),
            Some(Engine::Cloud) if key.is_none() => Some(WM_ASK_KEY),
            Some(Engine::Local) if !model::is_installed() => Some(WM_USE_LOCAL),
            _ => None,
        };
        if let Some(message) = ask {
            unsafe { PostMessageW(self.hwnd, message, 0, 0) };
            return self.refresh();
        }
        self.pending += 1;
        self.refresh();
        thread::spawn(move || {
            let result = match key {
                Some(key) if engine == Some(Engine::Cloud) => {
                    let r = logic::request(&key, &wav);
                    http(logic::host(&key), "POST", r.path, &r.headers, &r.body).and_then(|(status, body)| logic::response(status, &body))
                }
                _ => local::transcribe(&model::folder(), &wav[logic::WAV_HEADER..]),
            };
            let result = Box::into_raw(Box::new(result));
            unsafe { if PostMessageW(hwnd as HWND, WM_RESULT, 0, result as LPARAM) == 0 { drop(Box::from_raw(result)); } }
        });
    }

    fn on_result(&mut self, result: Result<String, String>) {
        self.pending -= 1;
        self.last_used = Instant::now();
        match result.and_then(|text| if text.is_empty() { Ok(()) } else { self.insert(&text) }) {
            Ok(()) => { self.error = None; self.refresh() }
            Err(e) => self.fail(e),
        }
    }

    fn fail(&mut self, error: String) {
        unsafe { MessageBeep(MB_ICONERROR) };
        self.error = Some(error.chars().map(|c| if c.is_control() { ' ' } else { c }).take(80).collect());
        self.refresh();
    }

    /// Paste via clipboard, then put the user's clipboard back (unless something else changed it meanwhile).
    fn insert(&mut self, text: &str) -> Result<(), String> {
        unsafe {
            let _open = Clipboard::open(self.hwnd)?;
            // Two pastes in a row: the clipboard still holds our previous text, keep what was saved before it.
            let formats = match self.clipboard.take() {
                Some(old) if old.sequence == GetClipboardSequenceNumber() => old.formats,
                _ => clipboard_formats(),
            };
            EmptyClipboard();
            let bytes: Vec<u8> = wide(text).iter().flat_map(|u| u.to_le_bytes()).collect();
            let ok = set_clipboard(CF_TEXT_UTF16, &bytes);
            drop(_open);
            self.clipboard = Some(SavedClipboard { formats, sequence: GetClipboardSequenceNumber() });
            SetTimer(self.hwnd, TIMER_RESTORE, 1000, None);
            if !ok { return Err("Can’t write to the clipboard".into()); }

            let key = |vk: VIRTUAL_KEY, flags| INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
            };
            let v = b'V' as VIRTUAL_KEY;
            let keys = [key(VK_CONTROL, 0), key(v, 0), key(v, KEYEVENTF_KEYUP), key(VK_CONTROL, KEYEVENTF_KEYUP)];
            if SendInput(4, keys.as_ptr(), size_of::<INPUT>() as i32) != 4 { return Err("Can’t paste into this app".into()); }
        }
        Ok(())
    }

    fn restore_clipboard(&mut self) {
        let Some(saved) = self.clipboard.take() else { return };
        unsafe {
            let Ok(_open) = Clipboard::open(self.hwnd) else { return };
            if GetClipboardSequenceNumber() != saved.sequence { return; }
            EmptyClipboard();
            for (format, bytes) in &saved.formats { set_clipboard(*format, bytes); }
        }
    }

    fn refresh(&self) { self.tray(NIM_MODIFY) }

    fn tray(&self, message: NOTIFY_ICON_MESSAGE) {
        let (icon, tip) = if self.recorder.is_some() { (ICON_RECORDING, "Hevi: recording".to_string()) }
            else if self.pending > 0 { (ICON_BUSY, "Hevi: turning speech into text".to_string()) }
            else if let Some(e) = &self.error { (ICON_ERROR, format!("Hevi: error: {e}")) }
            else { (ICON_READY, "Hevi: hold Right Ctrl to talk".to_string()) };
        unsafe {
            let mut data: NOTIFYICONDATAW = zeroed();
            data.cbSize = size_of::<NOTIFYICONDATAW>() as u32;
            data.hWnd = self.hwnd;
            data.uID = 1;
            data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
            data.uCallbackMessage = WM_TRAY;
            // LR_SHARED: Windows caches the icon, nothing to free.
            data.hIcon = LoadImageW(GetModuleHandleW(null()), icon as *const u16, IMAGE_ICON,
                                    GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED);
            let mut text = [0u16; 128];
            for (to, from) in text[..127].iter_mut().zip(tip.encode_utf16()) { *to = from; }
            data.szTip = text;
            Shell_NotifyIconW(message, &data);
        }
    }
}

fn beep(frequency: u32) {
    thread::spawn(move || unsafe { Beep(frequency, 60) }); // Beep blocks until the sound ends
}

unsafe fn show_menu(hwnd: HWND) {
    let Some((error, has_wav, updating)) = with(|a| (a.error.clone(), a.last_wav.is_some(), a.updating)) else { return };
    let menu = CreatePopupMenu();
    let add = |id: usize, enabled: bool, text: &str| { AppendMenuW(menu, MF_STRING | if enabled { 0 } else { MF_GRAYED }, id, wide(&text.replace('&', "&&")).as_ptr()); };
    if let Some(e) = error { add(0, false, &format!("Error: {e}")); }
    // Only shown when an update couldn't be installed automatically.
    if updating { add(CMD_UPDATE, false, "Updating…"); } else if let Some(version) = updater::failed() { add(CMD_UPDATE, true, &format!("Update to {version}")); }
    add(CMD_RETRY, has_wav, "Retry last recording");
    let (engine, speech) = (engine(), CreatePopupMenu());
    let choice = |id: usize, on: bool, text: *const u16| { AppendMenuW(speech, MF_STRING | if on { MF_CHECKED } else { 0 }, id, text); };
    let supported = local::is_supported();
    choice(CMD_LOCAL, engine == Some(Engine::Local), if supported { w!("On this computer (free)") } else { w!("On this computer (processor too old)") });
    if !supported { EnableMenuItem(speech, CMD_LOCAL as u32, MF_GRAYED); }
    choice(CMD_CLOUD, engine == Some(Engine::Cloud), w!("Cloud (OpenAI or ElevenLabs)"));
    AppendMenuW(speech, MF_SEPARATOR, 0, null());
    choice(CMD_KEY, false, w!("API key…"));
    if model::is_installed() { choice(CMD_REMOVE_MODEL, false, w!("Delete downloaded model")); }
    AppendMenuW(menu, MF_POPUP, speech as usize, w!("Speech recognition"));
    AppendMenuW(menu, MF_SEPARATOR, 0, null());
    add(CMD_ABOUT, true, "About Hevi");
    add(CMD_QUIT, true, "Quit Hevi");
    let mut at = POINT { x: 0, y: 0 };
    GetCursorPos(&mut at);
    SetForegroundWindow(hwnd); // otherwise the menu does not close when clicking elsewhere
    modal(|| { TrackPopupMenu(menu, TPM_RIGHTBUTTON, at.x, at.y, 0, hwnd, null()); });
    DestroyMenu(menu);
}

unsafe fn command(hwnd: HWND, id: usize) {
    match id {
        CMD_RETRY => {
            // Clicking the tray took focus away: give it back to the window the text is for.
            if let Some(target) = with(|a| a.target) { SetForegroundWindow(target); }
            with(|a| a.send());
        }
        CMD_KEY => ask_key(hwnd),
        CMD_LOCAL => use_local(hwnd),
        CMD_CLOUD => use_cloud(hwnd),
        CMD_REMOVE_MODEL => {
            local::unload();
            if let Err(e) = model::remove() { with(|a| a.fail(e)); }
        }
        CMD_ABOUT => modal(|| {
            use windows::Win32::UI::{Controls::TDCBF_OK_BUTTON, WindowsAndMessaging::IDOK};
            shell::show(windows::Win32::Foundation::HWND(hwnd), windows::core::w!("About Hevi"), &format!("Hevi {}", updater::VERSION), &shell::copyright(), TDCBF_OK_BUTTON, IDOK);
        }),
        CMD_UPDATE => {
            with(|a| a.updating = true);
            let hwnd = hwnd as usize;
            thread::spawn(move || {
                let result = Box::into_raw(Box::new(updater::check()));
                if PostMessageW(hwnd as HWND, WM_UPDATED, 0, result as LPARAM) == 0 { drop(Box::from_raw(result)); }
            });
        }
        CMD_QUIT => { DestroyWindow(hwnd); }
        _ => {}
    }
}

// ---- Updates ----

unsafe fn every_minute(hwnd: HWND) {
    updater::check_if_due(|| {});
    let unused = with(|a| {
        if a.recorder.is_some() || a.pending > 0 || a.updating || a.clipboard.is_some() || MODAL.load(Ordering::Relaxed) { a.last_used = Instant::now(); }
        a.last_used.elapsed() > updater::unused_time()
    });
    if with(|a| a.recorder.is_none() && a.pending == 0 && a.last_used.elapsed().as_secs() > 600) == Some(true) { local::unload(); }
    if unused == Some(true) && updater::is_ready() { restart(hwnd, true); }
}

/// Replaces the exe before quitting: if that fails, keep running instead of restarting over and over.
unsafe fn restart(hwnd: HWND, background: bool) {
    let exe = std::env::current_exe();
    match (updater::replace_app(), exe) {
        (Ok(true), Ok(exe)) => {
            // The new copy starts before this one is gone.
            with(|a| CloseHandle(a.single));
            updater::reopen(&exe, background);
            DestroyWindow(hwnd);
        }
        (Err(e), _) if !background => update_failed(hwnd, &e),
        _ => {}
    }
}

unsafe fn update_failed(hwnd: HWND, reason: &str) {
    let text = wide(&format!("Couldn’t update Hevi\n\n{reason}\n\nYou can download the new version and replace the app yourself. Open the download page?"));
    modal(|| if MessageBoxW(hwnd, text.as_ptr(), w!("Hevi"), MB_YESNO | MB_ICONWARNING) == IDYES { shell::open(updater::PAGE); });
}

// ---- On this computer or in the cloud ----

unsafe fn choose_engine(hwnd: HWND) {
    if !local::is_supported() { return ask_key(hwnd); }
    use windows::core::{w, HSTRING, PCWSTR};
    use windows::Win32::UI::Controls::*;
    let local = HSTRING::from(format!("On this computer\nFree, works offline, and your voice never leaves your computer. Downloads {} MB once. Makes more mistakes, above all with English words inside Vietnamese.", model::MEGABYTES));
    let buttons = [
        TASKDIALOG_BUTTON { nButtonID: CMD_LOCAL as i32, pszButtonText: PCWSTR(local.as_ptr()) },
        TASKDIALOG_BUTTON { nButtonID: CMD_CLOUD as i32, pszButtonText: w!("In the cloud\nThe most accurate. Needs your own OpenAI or ElevenLabs API key, about $3 a month for 30 minutes a day.") },
    ];
    let config = TASKDIALOGCONFIG {
        cbSize: size_of::<TASKDIALOGCONFIG>() as u32,
        hwndParent: windows::Win32::Foundation::HWND(hwnd),
        dwFlags: TDF_USE_COMMAND_LINKS | TDF_ALLOW_DIALOG_CANCELLATION,
        dwCommonButtons: TDCBF_CANCEL_BUTTON,
        pszWindowTitle: w!("Hevi"),
        pszMainInstruction: w!("How should Hevi turn your voice into text?"),
        pszContent: w!("You can change this at any time: click the microphone in the notification area, then Speech recognition."),
        cButtons: buttons.len() as u32,
        pButtons: buttons.as_ptr(),
        ..Default::default()
    };
    let mut button = 0;
    modal(|| { let _ = TaskDialogIndirect(&config, Some(&mut button), None, None); });
    match button as usize {
        CMD_LOCAL => use_local(hwnd),
        CMD_CLOUD => use_cloud(hwnd),
        _ => {}
    }
}

unsafe fn use_local(hwnd: HWND) {
    let mut ready = Ok(model::is_installed());
    if ready == Ok(false) { modal(|| ready = model::download(windows::Win32::Foundation::HWND(hwnd))); }
    match ready {
        Ok(true) => {
            set_engine(Engine::Local);
            with(|a| { a.error = None; a.refresh() });
        }
        Ok(false) => {}
        Err(e) => { with(|a| a.fail(e)); }
    }
}

unsafe fn use_cloud(hwnd: HWND) {
    if read_key().is_some() { set_engine(Engine::Cloud) } else { ask_key(hwnd) }
}

// ---- API key ----

unsafe fn ask_key(hwnd: HWND) {
    modal(|| { DialogBoxParamW(GetModuleHandleW(null()), KEY_DIALOG as *const u16, hwnd, Some(key_dialog), 0); });
}

unsafe extern "system" fn key_dialog(dialog: HWND, msg: u32, wp: WPARAM, _: LPARAM) -> isize {
    match (msg, (wp & 0xFFFF) as i32) {
        (WM_INITDIALOG, _) => {
            SetForegroundWindow(dialog);
            1 // focus the key field
        }
        (WM_COMMAND, IDOK) => {
            let mut text = [0u16; 512];
            let n = GetDlgItemTextW(dialog, KEY_FIELD, text.as_mut_ptr(), text.len() as i32) as usize;
            let key = String::from_utf16_lossy(&text[..n]);
            let key = key.trim();
            // The key goes into an HTTP header, so only plain characters are allowed.
            if !key.bytes().all(|b| b.is_ascii_graphic()) {
                MessageBoxW(dialog, w!("The key has characters that a key can’t have. Copy it again."), w!("Hevi"), MB_ICONWARNING);
            } else if !key.is_empty() && !write_key(key) {
                MessageBoxW(dialog, w!("Couldn’t save the key in Windows Credential Manager."), w!("Hevi"), MB_ICONERROR);
            } else {
                if !key.is_empty() { set_engine(Engine::Cloud); }
                EndDialog(dialog, 1);
            }
            1
        }
        (WM_COMMAND, IDCANCEL) => { EndDialog(dialog, 0); 1 }
        _ => 0,
    }
}

const CREDENTIAL: *const u16 = w!("Hevi API key");

fn read_key() -> Option<String> {
    unsafe {
        let mut c: *mut CREDENTIALW = null_mut();
        if CredReadW(CREDENTIAL, CRED_TYPE_GENERIC, 0, &mut c) == 0 { return None; }
        let blob = std::slice::from_raw_parts((*c).CredentialBlob, (*c).CredentialBlobSize as usize).to_vec();
        CredFree(c as *const _);
        String::from_utf8(blob).ok()
    }
}

fn write_key(key: &str) -> bool {
    unsafe {
        let mut c: CREDENTIALW = zeroed();
        c.Type = CRED_TYPE_GENERIC;
        c.TargetName = CREDENTIAL as *mut u16;
        c.UserName = w!("Hevi") as *mut u16;
        c.CredentialBlob = key.as_ptr() as *mut u8;
        c.CredentialBlobSize = key.len() as u32;
        c.Persist = CRED_PERSIST_LOCAL_MACHINE;
        CredWriteW(&c, 0) != 0
    }
}

// ---- Microphone ----

const MIC_ERROR: &str = "Can’t record. Check Settings → Privacy → Microphone";
const CHUNK: usize = logic::SAMPLE_RATE as usize * 2 / 10; // 100 ms

#[repr(C, align(8))] // WAVEHDR is packed in windows-sys, so ask for the alignment Windows expects
struct Buffer { header: WAVEHDR, data: [u8; CHUNK] }

/// Buffers are filled in the order they were queued, so `next` is always the oldest one.
#[allow(clippy::vec_box)] // Windows keeps pointers to the buffers, they must not move
struct Recorder { device: HWAVEIN, buffers: Vec<Box<Buffer>>, next: usize, pcm: Vec<u8> }

impl Recorder {
    fn start(hwnd: HWND) -> Result<Self, String> {
        unsafe {
            let format = WAVEFORMATEX {
                wFormatTag: WAVE_FORMAT_PCM as u16, nChannels: 1, nSamplesPerSec: logic::SAMPLE_RATE,
                nAvgBytesPerSec: logic::SAMPLE_RATE * 2, nBlockAlign: 2, wBitsPerSample: 16, cbSize: 0,
            };
            let mut device: HWAVEIN = null_mut();
            if waveInOpen(&mut device, WAVE_MAPPER, &format, hwnd as usize, 0, CALLBACK_WINDOW) != 0 { return Err(MIC_ERROR.into()); }
            let mut r = Recorder { device, buffers: Vec::new(), next: 0, pcm: Vec::new() };
            for _ in 0..20 {
                let mut b: Box<Buffer> = Box::new(zeroed());
                b.header.lpData = b.data.as_mut_ptr();
                b.header.dwBufferLength = CHUNK as u32;
                let header: *mut WAVEHDR = &raw mut b.header;
                r.buffers.push(b);
                if waveInPrepareHeader(device, header, size_of::<WAVEHDR>() as u32) != 0
                    || waveInAddBuffer(device, header, size_of::<WAVEHDR>() as u32) != 0 { return Err(MIC_ERROR.into()); }
            }
            if waveInStart(device) != 0 { return Err(MIC_ERROR.into()); }
            Ok(r)
        }
    }

    fn drain(&mut self, requeue: bool) {
        for _ in 0..self.buffers.len() {
            let b = &mut *self.buffers[self.next];
            unsafe {
                // Windows sets the flag from its own thread.
                if addr_of!(b.header.dwFlags).read_volatile() & WHDR_DONE == 0 { return; }
                let n = b.header.dwBytesRecorded as usize;
                self.pcm.extend_from_slice(&b.data[..n.min(CHUNK)]);
                if requeue {
                    waveInAddBuffer(self.device, &raw mut b.header, size_of::<WAVEHDR>() as u32);
                }
            }
            self.next = (self.next + 1) % self.buffers.len();
        }
    }

    fn stop(mut self) -> Vec<u8> {
        unsafe { waveInReset(self.device) }; // hands back every buffer, including the half-filled one
        self.drain(false);
        std::mem::take(&mut self.pcm)
    }
}

impl Drop for Recorder {
    fn drop(&mut self) {
        unsafe {
            waveInReset(self.device);
            for b in &mut self.buffers { waveInUnprepareHeader(self.device, &raw mut b.header, size_of::<WAVEHDR>() as u32); }
            waveInClose(self.device);
        }
    }
}

// ---- Clipboard ----

struct Clipboard;

impl Clipboard {
    unsafe fn open(hwnd: HWND) -> Result<Self, String> {
        for _ in 0..20 { // another app may hold it for a moment
            if OpenClipboard(hwnd) != 0 { return Ok(Clipboard); }
            thread::sleep(std::time::Duration::from_millis(10));
        }
        Err("Another app is using the clipboard".into())
    }
}

impl Drop for Clipboard {
    fn drop(&mut self) { unsafe { CloseClipboard() }; }
}

unsafe fn clipboard_formats() -> Vec<(u32, Vec<u8>)> {
    let (mut out, mut format) = (Vec::new(), 0);
    loop {
        format = EnumClipboardFormats(format);
        if format == 0 { return out; }
        // These are GDI handles or private to their owner, not memory. Windows rebuilds bitmaps from CF_DIB.
        if matches!(format, 2 | 3 | 9 | 14 | 0x80..=0x8E | 0x200..=0x3FF) { continue; }
        let handle = GetClipboardData(format);
        if handle.is_null() { continue; }
        let (size, data) = (GlobalSize(handle), GlobalLock(handle));
        if data.is_null() { continue; }
        out.push((format, std::slice::from_raw_parts(data as *const u8, size).to_vec()));
        GlobalUnlock(handle);
    }
}

unsafe fn set_clipboard(format: u32, bytes: &[u8]) -> bool {
    let handle = GlobalAlloc(GMEM_MOVEABLE, bytes.len().max(1));
    if handle.is_null() { return false; }
    copy_nonoverlapping(bytes.as_ptr(), GlobalLock(handle) as *mut u8, bytes.len());
    GlobalUnlock(handle);
    if SetClipboardData(format, handle).is_null() { GlobalFree(handle); return false; }
    true // the clipboard owns the memory now
}

// ---- HTTPS ----

struct Http(*mut core::ffi::c_void);

impl Drop for Http {
    fn drop(&mut self) { unsafe { WinHttpCloseHandle(self.0) }; }
}

fn http(host: &str, method: &str, path: &str, headers: &str, body: &[u8]) -> Result<(u32, Vec<u8>), String> {
    // One session for the whole run, so connections are kept and reused.
    static SESSION: OnceLock<usize> = OnceLock::new();
    unsafe fn check(handle: *mut core::ffi::c_void) -> Result<Http, String> { if handle.is_null() { Err(network_error()) } else { Ok(Http(handle)) } }
    unsafe {
        let session = *SESSION.get_or_init(|| {
            let s = WinHttpOpen(w!("Hevi"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null(), null(), 0);
            WinHttpSetTimeouts(s, 10_000, 10_000, 30_000, 30_000);
            s as usize
        }) as *mut core::ffi::c_void;
        let connection = check(WinHttpConnect(session, wide(host).as_ptr(), 443, 0))?;
        let request = check(WinHttpOpenRequest(connection.0, wide(method).as_ptr(), wide(path).as_ptr(), null(), null(), null(), WINHTTP_FLAG_SECURE))?;
        // A redirect would send the API key to another address.
        let no_redirect = WINHTTP_DISABLE_REDIRECTS;
        if WinHttpSetOption(request.0, WINHTTP_OPTION_DISABLE_FEATURE, &no_redirect as *const _ as *const _, 4) == 0 { return Err(network_error()); }
        let headers = wide(headers);
        if WinHttpSendRequest(request.0, if headers.len() > 1 { headers.as_ptr() } else { null() }, headers.len() as u32 - 1,
                              body.as_ptr() as *const _, body.len() as u32, body.len() as u32, 0) == 0
            || WinHttpReceiveResponse(request.0, null_mut()) == 0 { return Err(network_error()); }
        let (mut status, mut size) = (0u32, 4u32);
        WinHttpQueryHeaders(request.0, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null(), &mut status as *mut _ as *mut _, &mut size, null_mut());
        let (mut out, mut chunk) = (Vec::new(), [0u8; 8192]);
        loop {
            let mut n = 0;
            if WinHttpReadData(request.0, chunk.as_mut_ptr() as *mut _, chunk.len() as u32, &mut n) == 0 { return Err(network_error()); }
            if n == 0 { return Ok((status, out)); }
            out.extend_from_slice(&chunk[..n as usize]);
        }
    }
}

fn network_error() -> String {
    format!("Can’t reach the server (code {}). Check the connection", unsafe { GetLastError() })
}
