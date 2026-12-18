//! The UE4SS frontend links the same package reader used by the standalone DLL.
#[path = "../../common/package_discovery.rs"]
mod package_discovery;
use std::{ffi::{CStr, CString, c_char}, panic::{AssertUnwindSafe, catch_unwind}, path::Path};

/// UTF-8 input. Returned JSON is owned here and must be released with the paired
/// free function; neither allocator nor Rust exceptions cross the C++ boundary.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn assetbridge_read_packages(path: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| -> anyhow::Result<String> {
        anyhow::ensure!(!path.is_null(), "Missing container path");
        let path = unsafe { CStr::from_ptr(path) }.to_str()?;
        Ok(serde_json::to_string(&package_discovery::discover(Path::new(path))?)?)
    }));
    let text = match result {
        Ok(Ok(json)) => json,
        Ok(Err(error)) => serde_json::json!({"error": format!("{error:#}")}).to_string(),
        Err(_) => serde_json::json!({"error": "Malformed container rejected by package reader"}).to_string(),
    };
    CString::new(text).expect("JSON cannot contain a literal NUL").into_raw()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn assetbridge_free_package_json(value: *mut c_char) {
    if !value.is_null() { drop(unsafe { CString::from_raw(value) }); }
}
