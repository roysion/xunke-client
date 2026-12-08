//! 四端共用的 C ABI 出口（Flutter 经 `flutter_rust_bridge` 或直接 FFI 调用）。
//!
//! 现阶段只暴露最小面：版本号与量表校验，用于打通构建链路。
//! 所有跨越 FFI 的字符串由调用方通过 `xunke_string_free` 释放。

use std::ffi::{c_char, CStr, CString};

fn to_c(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// 返回核心库版本，形如 `xunke-core/0.1.0`。
#[no_mangle]
pub extern "C" fn xunke_version() -> *mut c_char {
    to_c(format!("xunke-core/{}", env!("CARGO_PKG_VERSION")))
}

/// 校验量表 JSON，成功返回 null，失败返回错误信息（需释放）。
///
/// # Safety
/// `json_ptr` 必须是有效的、以 NUL 结尾的 UTF-8 字符串。
#[no_mangle]
pub unsafe extern "C" fn xunke_rubric_validate(json_ptr: *const c_char) -> *mut c_char {
    if json_ptr.is_null() {
        return to_c("量表 JSON 为空".into());
    }
    let s = match unsafe { CStr::from_ptr(json_ptr) }.to_str() {
        Ok(s) => s,
        Err(_) => return to_c("量表 JSON 不是合法 UTF-8".into()),
    };
    match xunke_rubric::Rubric::from_json(s).and_then(|r| {
        r.validate()?;
        Ok(r)
    }) {
        Ok(_) => std::ptr::null_mut(),
        Err(e) => to_c(e.to_string()),
    }
}

/// 释放本库返回的字符串。
///
/// # Safety
/// 只能传入本库返回的指针，且只能释放一次。
#[no_mangle]
pub unsafe extern "C" fn xunke_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_prefixed() {
        let p = xunke_version();
        let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_string();
        unsafe { xunke_string_free(p) };
        assert!(s.starts_with("xunke-core/"));
    }

    #[test]
    fn null_json_reports_error() {
        let p = unsafe { xunke_rubric_validate(std::ptr::null()) };
        assert!(!p.is_null());
        unsafe { xunke_string_free(p) };
    }
}
