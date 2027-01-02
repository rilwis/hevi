//! Speech to text on this computer, with TinyASR. Vietnamese and English are two models and a recording uses
//! one of them, picked by a third, small model. Port of ../mac/Sources/Core/LocalTranscriber.swift.

use std::path::Path;
use std::sync::{Mutex, MutexGuard};
use tinyasr::{lid, Models, Transcription, DEFAULT_BEAM};

/// English words often said inside Vietnamese sentences. The model favors them slightly: 10.0% wrong words
/// instead of 11.8% on the 15 recordings of ../bench. Keep the score low: the default one drops whole phrases.
const HINTS: &str = "file task link topic assign email Gmail pull request review code commit push merge plugin site domain server default post select builder developer dev comment constant filter block bounce thank you segment folder Git GitHub Slack Asana WordPress";

struct Loaded { vietnamese: Models, english: Models, language: lid::Model }

static LOADED: Mutex<Option<Loaded>> = Mutex::new(None);

/// Without AVX2 (Intel before 2013, AMD before 2015, some Celerons) a sentence can take 20 seconds.
pub fn is_supported() -> bool {
    #[cfg(target_arch = "x86_64")]
    return is_x86_feature_detected!("avx2") && is_x86_feature_detected!("fma");
    #[cfg(not(target_arch = "x86_64"))]
    true
}

fn load(folder: &Path) -> Result<MutexGuard<'static, Option<Loaded>>, String> {
    let mut loaded = LOADED.lock().unwrap();
    if loaded.is_none() {
        let vad = folder.join("silero_vad.onnx");
        // Two threads share one core on most computers, and using both makes it slower.
        let threads = std::thread::available_parallelism().map_or(1, |n| n.get() / 2).clamp(1, 8);
        let recognizer = |name: &str| {
            let mut model = Models::load_file(folder.join(name), &vad)?;
            model.set_threads(threads);
            Ok::<_, String>(model)
        };
        let mut language = lid::Model::from_file(folder.join("tinylid.bin"))?;
        language.set_vad(&std::fs::read(&vad).map_err(|e| e.to_string())?)?;
        *loaded = Some(Loaded { vietnamese: recognizer("vi.tzf")?, english: recognizer("en-ru-uk.tzf")?, language });
    }
    Ok(loaded)
}

/// Loads the models while the user speaks.
pub fn warm_up(folder: &Path) { drop(load(folder)); }

/// Frees about 120 MB.
pub fn unload() { *LOADED.lock().unwrap() = None; }

/// `pcm`: 16 kHz mono PCM16, which is what the app records.
pub fn transcribe(folder: &Path, pcm: &[u8]) -> Result<String, String> {
    let samples: Vec<f32> = pcm.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0).collect();
    let loaded = load(folder)?;
    let Loaded { vietnamese, english, language } = loaded.as_ref().unwrap();
    // Vietnamese unless it is clearly English: on short recordings a wrong "en" scored at most 0.08, a right one at least 0.16.
    let is_english = language.detect(&samples, &["vi", "en"]).is_some_and(|(l, p)| l == "en" && p >= 0.15);
    let mut speech = if is_english { Transcription::new(english, "en", DEFAULT_BEAM)? } else { Transcription::new(vietnamese, "vi", DEFAULT_BEAM)? };
    if !is_english { speech.set_context(&[(HINTS, 2.0)], 0.5); }
    speech.push(&samples);
    speech.finish();
    Ok(speech.flatten().map(|word| word.text).collect::<Vec<_>>().join(" "))
}

/// Unpacks a .gz file. Its checksum is not read: the caller has already checked the whole file.
pub fn gunzip(file: &[u8], limit: usize) -> Option<Vec<u8>> {
    let (flags, mut rest) = (*file.get(3)?, file.strip_prefix(&[0x1f, 0x8b, 8])?.get(7..)?);
    if flags & 4 != 0 {
        let n = u16::from_le_bytes([*rest.first()?, *rest.get(1)?]) as usize;
        rest = rest.get(2 + n..)?;
    }
    // The original name and a comment, both ending with a zero
    for flag in [8, 16] {
        if flags & flag != 0 { rest = &rest[rest.iter().position(|&b| b == 0)? + 1..]; }
    }
    if flags & 2 != 0 { rest = rest.get(2..)?; }
    miniz_oxide::inflate::decompress_to_vec_with_limit(rest, limit).ok()
}

#[cfg(test)]
mod tests {
    #[test]
    fn gunzip() {
        // printf hello | gzip, without and with the name "a"
        let body = [0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x86, 0xa6, 0x10, 0x36, 5, 0, 0, 0];
        let plain = [&[0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3][..], &body].concat();
        let named = [&[0x1f, 0x8b, 8, 8, 0, 0, 0, 0, 0, 3, b'a', 0][..], &body].concat();
        assert_eq!(super::gunzip(&plain, 99).unwrap(), b"hello");
        assert_eq!(super::gunzip(&named, 99).unwrap(), b"hello");
        assert!(super::gunzip(&plain, 3).is_none() && super::gunzip(&named[..11], 99).is_none() && super::gunzip(b"hello", 99).is_none());
    }
}
