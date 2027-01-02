use crate::{local, model, updater};

#[test]
fn update_rules() {
    assert!(updater::is_newer("1.0.10", "1.0.9") && updater::is_newer("1.1", "1.0.9"));
    assert!(!updater::is_newer("1.0.1", "1.0.1") && !updater::is_newer("1.0", "1.0.0") && !updater::is_newer("1.0.1", "1.1.0"));
    // Made with the real key: ./sign.sh 1.2.3 on a file holding "hello".
    let (key, file) = (include_bytes!("../update-key.bin"), include_bytes!("../tests/hello"));
    assert!(updater::verify(key, "1.2.3", file));
    assert!(!updater::verify(key, "1.2.4", file) && !updater::verify(key, "1.2.3", b"hello"));
    let mut changed = *file;
    changed[0] ^= 1;
    assert!(!updater::verify(key, "1.2.3", &changed));
}

/// Downloads the real models (76 MB) and recognizes speech.wav, which build.ps1 makes with a voice of Windows.
#[test]
fn speech_on_this_computer() {
    let wav = std::fs::read("target/speech.wav").unwrap();
    let samples = wav.windows(4).position(|w| w == b"data").unwrap() + 8;
    model::install(&Default::default()).unwrap();
    assert!(model::is_installed());
    local::warm_up(&model::folder());
    let start = std::time::Instant::now();
    let text = local::transcribe(&model::folder(), &wav[samples..]).unwrap();
    println!("{:.2} s: {text}", start.elapsed().as_secs_f32());
    // It hears "poll request". This only tests that recognition works here: ../bench measures how well.
    assert!(text.contains("check whether the code can be shorter"), "{text}");
    assert_eq!(local::transcribe(&model::folder(), &[0; 32000]).unwrap(), "", "silence");
    local::unload();
    model::remove().unwrap();
    assert!(!model::is_installed());
}
