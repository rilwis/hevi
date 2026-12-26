use crate::updater;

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
