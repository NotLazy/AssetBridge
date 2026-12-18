//! Developer harness only. Not included in the user distribution.
fn main() -> anyhow::Result<()> {
    let path = std::env::args_os()
        .nth(1)
        .expect("usage: generate <Voyage directory>");
    assetbridge_runtime::run(std::path::Path::new(&path))
}
