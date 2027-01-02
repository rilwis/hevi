//! Everything that does not touch Windows: hotkey rules, WAV, API request and response.

// Winners of the Vietnamese benchmark in ../bench for each provider. Same as the Mac app.
const ELEVEN_MODEL: &str = "scribe_v1";
const OPENAI_MODEL: &str = "gpt-4o-mini-transcribe";
const OPENAI_PROMPT: &str = "Tiếng Việt, có thể xen thuật ngữ tiếng Anh (commit, PR, plugin, email…); giữ nguyên chính tả tiếng Anh, dùng dấu câu và viết hoa đúng.";
const BOUNDARY: &str = "hevi-5f1c9a7e2b8d4036";

pub const SAMPLE_RATE: u32 = 16000;

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Action { None, Start, Cancel, Finish }

/// Hold to talk, release to insert. Double-tap to lock hands-free; tap again to finish.
/// Port of ../mac/Sources/Core/Hotkey.swift. Times are in seconds.
pub struct Hotkey { recording: bool, locked: bool, ignore_up: bool, down_at: f64, last_short_tap: f64 }

impl Hotkey {
    const SHORT_TAP: f64 = 0.3;
    const DOUBLE_TAP_GAP: f64 = 0.4;

    pub fn new() -> Self {
        Hotkey { recording: false, locked: false, ignore_up: false, down_at: 0.0, last_short_tap: -10.0 }
    }

    pub fn down(&mut self, t: f64) -> Action {
        if self.locked {
            self.locked = false;
            self.recording = false;
            self.ignore_up = true;
            return Action::Finish;
        }
        self.down_at = t;
        self.recording = true;
        Action::Start
    }

    pub fn up(&mut self, t: f64) -> Action {
        if std::mem::take(&mut self.ignore_up) || !self.recording { return Action::None; }
        if t - self.down_at < Self::SHORT_TAP {
            if self.down_at - self.last_short_tap < Self::DOUBLE_TAP_GAP {
                self.locked = true;
                self.last_short_tap = -10.0;
                return Action::None;
            }
            self.last_short_tap = t;
            self.recording = false;
            return Action::Cancel;
        }
        self.recording = false;
        Action::Finish
    }

    /// Another key while holding: Ctrl is being used for a shortcut, not to dictate.
    pub fn other_key(&mut self) -> Action {
        if !self.recording || self.locked { return Action::None; }
        self.recording = false;
        self.ignore_up = true;
        Action::Cancel
    }

    /// Recording could not start: forget this press.
    pub fn reset(&mut self) { *self = Self::new(); }
}

/// Bytes before the samples in the file that `wav` makes.
pub const WAV_HEADER: usize = 44;

/// 16 kHz mono PCM16 samples to a WAV file.
pub fn wav(pcm: &[u8]) -> Vec<u8> {
    let mut w = Vec::with_capacity(WAV_HEADER + pcm.len());
    w.extend(b"RIFF");
    w.extend((36 + pcm.len() as u32).to_le_bytes());
    w.extend(b"WAVEfmt ");
    w.extend(16u32.to_le_bytes());
    w.extend(1u16.to_le_bytes()); // PCM
    w.extend(1u16.to_le_bytes()); // mono
    w.extend(SAMPLE_RATE.to_le_bytes());
    w.extend((SAMPLE_RATE * 2).to_le_bytes());
    w.extend(2u16.to_le_bytes());
    w.extend(16u16.to_le_bytes());
    w.extend(b"data");
    w.extend((pcm.len() as u32).to_le_bytes());
    w.extend(pcm);
    w
}

// OpenAI keys start with "sk-", ElevenLabs keys with "sk_": one key field, no provider picker.
pub fn host(key: &str) -> &'static str {
    if key.starts_with("sk-") { "api.openai.com" } else { "api.elevenlabs.io" }
}

pub struct Request { pub path: &'static str, pub headers: String, pub body: Vec<u8> }

pub fn request(key: &str, wav: &[u8]) -> Request {
    let (path, auth, fields) = if key.starts_with("sk-") {
        ("/v1/audio/transcriptions", format!("Authorization: Bearer {key}"),
         [("model", OPENAI_MODEL), ("language", "vi"), ("prompt", OPENAI_PROMPT)])
    } else {
        ("/v1/speech-to-text", format!("xi-api-key: {key}"),
         [("model_id", ELEVEN_MODEL), ("language_code", "vi"), ("tag_audio_events", "false")])
    };
    let mut body = Vec::with_capacity(wav.len() + 1024);
    for (k, v) in fields {
        body.extend(format!("--{BOUNDARY}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n").as_bytes());
    }
    body.extend(format!("--{BOUNDARY}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n").as_bytes());
    body.extend(wav);
    body.extend(format!("\r\n--{BOUNDARY}--\r\n").as_bytes());
    Request { path, headers: format!("{auth}\r\nContent-Type: multipart/form-data; boundary={BOUNDARY}\r\n"), body }
}

pub fn response(status: u32, body: &[u8]) -> Result<String, String> {
    if status != 200 {
        return Err(format!("HTTP {status}: {}", String::from_utf8_lossy(&body[..body.len().min(200)])));
    }
    serde_json::from_slice::<serde_json::Value>(body).ok()
        .and_then(|v| v["text"].as_str().map(|s| s.trim().to_string()))
        .ok_or_else(|| "The server’s answer wasn’t understood".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hotkey() {
        use Action::*;
        let mut h = Hotkey::new();
        assert_eq!((h.down(0.0), h.up(1.0)), (Start, Finish), "hold");
        assert_eq!((h.down(5.0), h.up(5.1)), (Start, Cancel), "short tap ignored");
        assert_eq!((h.down(5.3), h.up(5.4), h.locked), (Start, None, true), "double tap locks");
        assert_eq!(h.other_key(), None, "typing does not stop a locked recording");
        assert_eq!((h.down(9.0), h.up(9.1), h.recording), (Finish, None, false), "tap ends lock");
        assert_eq!((h.down(10.0), h.other_key(), h.up(11.0)), (Start, Cancel, None), "ctrl+key cancels");
        assert_eq!((h.down(20.0), h.up(20.1), h.down(21.0), h.up(22.0)), (Start, Cancel, Start, Finish), "slow second press is a hold");
    }

    #[test]
    fn wav_header() {
        let w = wav(&[1, 2, 3, 4]);
        assert_eq!(w.len(), 48);
        assert_eq!(&w[4..8], &40u32.to_le_bytes());
        assert_eq!(&w[40..], &[4, 0, 0, 0, 1, 2, 3, 4]);
        assert_eq!(&w[WAV_HEADER..], &[1, 2, 3, 4]);
    }

    #[test]
    fn provider_from_key() {
        assert_eq!(host("sk-abc"), "api.openai.com");
        assert_eq!(host("sk_abc"), "api.elevenlabs.io");
        assert!(request("sk-abc", b"").headers.starts_with("Authorization: Bearer sk-abc\r\n"));
        assert!(request("sk_abc", b"").headers.starts_with("xi-api-key: sk_abc\r\n"));
    }

    #[test]
    fn responses() {
        let eleven = r#"{"language_code":"vi","words":[{"text":"sai"}],"text":" Ch\u00e0o \"b\u1ea1n\". "}"#;
        assert_eq!(response(200, eleven.as_bytes()).unwrap(), "Chào \"bạn\".");
        assert!(response(401, b"bad key").unwrap_err().contains("401"));
        assert!(response(200, b"<html>").is_err());
    }
}
