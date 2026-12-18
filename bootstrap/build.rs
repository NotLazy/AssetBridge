fn main() {
    println!("cargo:rerun-if-env-changed=ASSETBRIDGE_VERSION");
    let version = std::env::var("ASSETBRIDGE_VERSION")
        .unwrap_or_else(|_| std::env::var("CARGO_PKG_VERSION").unwrap());
    println!("cargo:rustc-env=ASSETBRIDGE_VERSION={version}");
    // Parser changes must invalidate generated compatibility even while test and
    // release iterations retain the same public version number.
    use std::{hash::{Hash, Hasher}, path::Path};
    fn fingerprint(path: &Path, state: &mut impl Hasher) {
        println!("cargo:rerun-if-changed={}", path.display());
        if path.is_dir() {
            let mut children: Vec<_> = std::fs::read_dir(path).unwrap().map(|e| e.unwrap().path()).collect();
            children.sort();
            for child in children { fingerprint(&child, state); }
        } else {
            path.to_string_lossy().hash(state);
            std::fs::read(path).unwrap().hash(state);
        }
    }
    let mut reader = std::collections::hash_map::DefaultHasher::new();
    fingerprint(Path::new("../vendor/retoc"), &mut reader);
    fingerprint(Path::new("../offline-oodle"), &mut reader);
    fingerprint(Path::new("../common"), &mut reader);
    println!("cargo:rustc-env=ASSETBRIDGE_READER_ID={:016x}", reader.finish());
}
