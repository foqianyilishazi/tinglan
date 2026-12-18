mod sources;

use lofty::{
    config::ParseOptions,
    file::{AudioFile, TaggedFileExt},
    probe::Probe,
    tag::Accessor,
};
use serde_json::{json, Value};
use std::ffi::{c_char, CStr, CString};

fn metadata(request: &Value) -> Option<Value> {
    let name = request["name"].as_str()?.trim();
    let (artist, title) = name.split_once(" - ").unwrap_or(("未知歌手", name));
    let file = Probe::open(request["path"].as_str()?)
        .ok()?
        .options(ParseOptions::new().read_cover_art(false))
        .guess_file_type()
        .ok()?
        .read()
        .ok()?;
    let tag = file.primary_tag().or_else(|| file.first_tag());
    let fallback = |text: Option<std::borrow::Cow<'_, str>>, default: &str| {
        text.as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(default.trim())
            .chars()
            .take(256)
            .collect::<String>()
    };
    Some(json!({
        "title": fallback(tag.and_then(|t| t.title()), title),
        "artist": fallback(tag.and_then(|t| t.artist()), artist),
        "album": fallback(tag.and_then(|t| t.album()), ""),
        "trackNumber": tag.and_then(|t| t.track()).filter(|n| *n > 0),
        "discNumber": tag.and_then(|t| t.disk()).filter(|n| *n > 0),
        "durationMs": file.properties().duration().as_millis()
    }))
}

fn handle(message: &[u8]) -> Option<Value> {
    let request: Value = serde_json::from_slice(message).ok()?;
    match request["op"].as_str()? {
        "metadata" => metadata(&request),
        "search" | "url" => sources::normalize(&request),
        _ => None,
    }
}

/// Returns UTF-8 JSON owned by this library, or null on failure.
/// # Safety
/// `message` must point to a live NUL-terminated string for this call.
#[no_mangle]
pub unsafe extern "C" fn openm_call(message: *const c_char) -> *mut c_char {
    if message.is_null() {
        return std::ptr::null_mut();
    }
    std::panic::catch_unwind(|| {
        let bytes = unsafe { CStr::from_ptr(message) }.to_bytes();
        CString::new(handle(bytes)?.to_string())
            .ok()
            .map(CString::into_raw)
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// Only pass null or an unreleased pointer returned by `openm_call`, once.
#[no_mangle]
pub unsafe extern "C" fn openm_free(result: *mut c_char) {
    if !result.is_null() {
        drop(unsafe { CString::from_raw(result) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn handles_bad_requests_without_unwinding() {
        assert!(handle(b"not json").is_none());
        assert!(handle(br#"{"op":"metadata","path":"not-a-file","name":"test"}"#).is_none());
        assert!(unsafe { openm_call(std::ptr::null()) }.is_null());
    }
}
