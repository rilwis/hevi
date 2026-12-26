//! Opening links and files, and settings in the registry.

use windows::core::{w, HRESULT, HSTRING, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Registry::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::{MESSAGEBOX_RESULT, SW_SHOWNORMAL};

const KEY: PCWSTR = w!("Software\\Hevi");

pub fn open(target: &str) {
    unsafe { ShellExecuteW(None, w!("open"), &HSTRING::from(target), None, None, SW_SHOWNORMAL) };
}

/// A message box that can hold links, written as `<a href="https://…">text</a>`. Returns the id of the clicked button.
pub fn show(owner: HWND, title: PCWSTR, heading: &str, text: &str, buttons: TASKDIALOG_COMMON_BUTTON_FLAGS, default: MESSAGEBOX_RESULT) -> MESSAGEBOX_RESULT {
    unsafe extern "system" fn clicked(_: HWND, message: u32, _: WPARAM, link: LPARAM, _: isize) -> HRESULT {
        if message == TDN_HYPERLINK_CLICKED.0 as u32 {
            open(&PCWSTR(link.0 as _).to_string().unwrap_or_default());
        }
        S_OK
    }
    let (heading, text) = (HSTRING::from(heading), HSTRING::from(text));
    let mut button = 0;
    unsafe {
        let config = TASKDIALOGCONFIG {
            cbSize: size_of::<TASKDIALOGCONFIG>() as u32,
            hwndParent: owner,
            hInstance: GetModuleHandleW(None).unwrap_or_default().into(),
            dwFlags: TDF_ENABLE_HYPERLINKS | TDF_ALLOW_DIALOG_CANCELLATION | TDF_SIZE_TO_CONTENT,
            dwCommonButtons: buttons,
            pszWindowTitle: title,
            Anonymous1: TASKDIALOGCONFIG_0 { pszMainIcon: PCWSTR(1 as _) }, // the app's icon
            pszMainInstruction: PCWSTR(heading.as_ptr()),
            pszContent: PCWSTR(text.as_ptr()),
            nDefaultButton: default.0,
            pfCallback: Some(clicked),
            ..Default::default()
        };
        let _ = TaskDialogIndirect(&config, Some(&mut button), None, None);
    }
    MESSAGEBOX_RESULT(button)
}

/// The copyright from Info.plist, with its second line as a link.
pub fn copyright() -> String {
    let notice = include_str!(concat!(env!("OUT_DIR"), "/copyright.txt"));
    match notice.split_once('\n') {
        Some((name, site)) => format!("{name}\n<a href=\"https://{site}\">{site}</a>"),
        None => notice.into(),
    }
}

pub fn load(name: PCWSTR) -> Option<u32> {
    load_from(KEY, name)
}

pub fn load_from(key: PCWSTR, name: PCWSTR) -> Option<u32> {
    let (mut value, mut len) = (0u32, 4u32);
    unsafe { RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_DWORD, None, Some(&mut value as *mut u32 as _), Some(&mut len)) }.is_ok().then_some(value)
}

pub fn save(name: PCWSTR, value: u32) {
    unsafe {
        let _ = RegSetKeyValueW(HKEY_CURRENT_USER, KEY, name, REG_DWORD.0, Some(&value as *const u32 as _), 4);
    }
}
