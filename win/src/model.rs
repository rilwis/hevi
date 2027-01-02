//! The TinyASR files, downloaded from Telegram's Hugging Face page only when the user wants them.
//! Port of ../mac/Sources/Core/LocalModel.swift.

use crate::{local, updater};
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, OnceLock};
use windows::core::{w, HRESULT, HSTRING, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::WindowsAndMessaging::{SendMessageW, IDCANCEL};

/// Names, sizes and hashes of the compressed downloads, pinned to one revision: a changed file is refused.
const PAGE: &str = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/e536ec4abc61625b162a37275b9bdb6b23c1cc5d/models";
const FILES: [(&str, usize, &str); 4] = [
    ("silero_vad.onnx", 1_936_861, "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
    ("tinylid.bin", 3_877_996, "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"),
    ("en-ru-uk.tzf", 33_400_935, "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
    ("vi.tzf", 36_794_068, "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe"),
];
const SIZE: usize = FILES[0].1 + FILES[1].1 + FILES[2].1 + FILES[3].1;
pub const MEGABYTES: usize = SIZE / 1_000_000;

/// Use a new folder name when the files change, so an updated app doesn't load old ones.
pub fn folder() -> PathBuf {
    PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap_or_default()).join("Hevi").join("tinyasr-10")
}

pub fn is_installed() -> bool { FILES.iter().all(|(name, ..)| folder().join(name).exists()) }

pub fn remove() -> Result<(), String> { fs::remove_dir_all(folder()).map_err(|e| e.to_string()) }

#[derive(Default)]
pub struct Progress { done: AtomicUsize, cancelled: AtomicBool, result: OnceLock<Result<(), String>> }

/// Skips the files that an earlier, interrupted download already finished.
pub fn install(progress: &Progress) -> Result<(), String> {
    let write_error = |e: std::io::Error| format!("Can't save the download: {e}");
    fs::create_dir_all(folder()).map_err(write_error)?;
    let mut before = 0;
    for (name, size, hash) in FILES {
        let file = folder().join(name);
        if !file.exists() {
            let archive = updater::get(&format!("{PAGE}/{name}.gz"), size, |n| {
                progress.done.store(before + n, Relaxed);
                !progress.cancelled.load(Relaxed)
            })?;
            let found: Option<String> = updater::sha256(&archive).map(|h| h.iter().map(|b| format!("{b:02x}")).collect());
            let data = if found.as_deref() == Some(hash) { local::gunzip(&archive, 64 << 20) } else { None };
            // Written next to its final place, then renamed, so a half-written file is never used.
            let part = folder().join(format!("{name}.part"));
            fs::write(&part, data.ok_or("The downloaded file is damaged. Try again.")?).map_err(write_error)?;
            fs::rename(part, file).map_err(write_error)?;
        }
        before += size;
        progress.done.store(before, Relaxed);
    }
    Ok(())
}

/// Downloads while showing a progress bar. False: the user cancelled.
pub fn download(owner: HWND) -> Result<bool, String> {
    unsafe extern "system" fn tick(dialog: HWND, message: u32, _: WPARAM, _: LPARAM, progress: isize) -> HRESULT {
        if message == TDN_TIMER.0 as u32 {
            let progress = &*(progress as *const Progress);
            SendMessageW(dialog, TDM_SET_PROGRESS_BAR_POS.0 as u32, Some(WPARAM(progress.done.load(Relaxed) * 100 / SIZE)), None);
            if progress.result.get().is_some() { SendMessageW(dialog, TDM_CLICK_BUTTON.0 as u32, Some(WPARAM(IDCANCEL.0 as usize)), None); }
        }
        S_OK
    }
    let progress = Arc::new(Progress::default());
    let worker = progress.clone();
    std::thread::spawn(move || { let _ = worker.result.set(install(&worker)); });
    let heading = HSTRING::from(format!("Downloading speech recognition ({MEGABYTES} MB)…"));
    let config = TASKDIALOGCONFIG {
        cbSize: size_of::<TASKDIALOGCONFIG>() as u32,
        hwndParent: owner,
        dwFlags: TDF_SHOW_PROGRESS_BAR | TDF_CALLBACK_TIMER | TDF_ALLOW_DIALOG_CANCELLATION,
        dwCommonButtons: TDCBF_CANCEL_BUTTON,
        pszWindowTitle: w!("Hevi"),
        pszMainInstruction: PCWSTR(heading.as_ptr()),
        pfCallback: Some(tick),
        lpCallbackData: Arc::as_ptr(&progress) as isize,
        ..Default::default()
    };
    let shown = unsafe { TaskDialogIndirect(&config, None, None, None) };
    progress.cancelled.store(true, Relaxed);
    shown.map_err(|e| e.message())?;
    progress.result.get().cloned().map_or(Ok(false), |r| r.map(|()| true))
}
