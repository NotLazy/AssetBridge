//! Offline adapter for retoc. AssetBridge never downloads or loads decoder DLLs.
use std::fmt;
#[derive(Debug)]
pub struct Error;
impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Oodle-compressed package is unsupported by the embedded offline reader; no external decoder is downloaded or loaded")
    }
}
impl std::error::Error for Error {}
pub enum Compressor { Mermaid }
pub enum CompressionLevel { Normal }
pub struct Oodle;
pub fn oodle() -> Result<&'static Oodle, Error> { Err(Error) }
impl Oodle {
    pub fn compress(&self, _: &[u8], _: Compressor, _: CompressionLevel) -> Result<Vec<u8>, Error> { Err(Error) }
    pub fn decompress(&self, _: &[u8], _: &mut [u8]) -> isize { -1 }
}
