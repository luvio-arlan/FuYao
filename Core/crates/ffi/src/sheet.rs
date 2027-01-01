//! A single call owns both the report and the edited ZIP. Input buffers are
//! borrowed, and binary data never travels through a JSON string.
use fuyasheet::{Error, MAX_BYTES, Output};
use std::ffi::{CString, c_char};
use std::ptr::{null_mut, slice_from_raw_parts_mut};

#[repr(C)]
pub struct FuyaSheetResult {
    pub json: *mut c_char,
    pub bytes: *mut u8,
    pub len: usize,
}

impl FuyaSheetResult {
    pub(super) fn new(json: String, bytes: Vec<u8>) -> Self {
        let json = CString::new(json).map_or(null_mut(), CString::into_raw);
        let len = bytes.len();
        let bytes = if len == 0 {
            null_mut()
        } else {
            Box::into_raw(bytes.into_boxed_slice()).cast::<u8>()
        };
        Self { json, bytes, len }
    }
    fn from_result(result: Result<Output, Error>) -> Self {
        match result {
            Err(e) => Self::new(serde_json::json!({"error":e}).to_string(), Vec::new()),
            Ok(output) => {
                #[derive(serde::Serialize)]
                struct Reply {
                    ok: fuyasheet::Report,
                }
                match serde_json::to_string(&Reply { ok: output.report }) {
                    Ok(text) => Self::new(text, output.bytes),
                    Err(_) => Self::new(r#"{"error":"internal"}"#.into(), Vec::new()),
                }
            }
        }
    }
}

/// # Safety
/// Each non-empty range must be a valid, read-only slice for this call. The
/// caller must pass the resulting structure once to fuya_sheet_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_sheet_call(
    spec: *const u8,
    spec_len: usize,
    book: *const u8,
    book_len: usize,
    source: *const u8,
    source_len: usize,
) -> FuyaSheetResult {
    let result = std::panic::catch_unwind(|| {
        if spec_len > 4_000_000 || book_len > MAX_BYTES || source_len > MAX_BYTES {
            return Err(Error::Limit);
        }
        if spec_len == 0
            || book_len == 0
            || spec.is_null()
            || book.is_null()
            || (source_len != 0 && source.is_null())
        {
            return Err(Error::Workbook);
        }
        // SAFETY: All three inputs are bounded and borrow the caller's buffers.
        let (spec, book, source) = unsafe {
            (
                std::slice::from_raw_parts(spec, spec_len),
                std::slice::from_raw_parts(book, book_len),
                if source_len == 0 {
                    &[][..]
                } else {
                    std::slice::from_raw_parts(source, source_len)
                },
            )
        };
        fuyasheet::run(
            serde_json::from_slice(spec).map_err(|_| Error::Value)?,
            book,
            source,
        )
    });
    FuyaSheetResult::from_result(result.unwrap_or(Err(Error::Workbook)))
}

/// # Safety
/// The unmodified result must be a live value returned by fuya_sheet_call or fuya_report_call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_sheet_free(result: FuyaSheetResult) {
    // SAFETY: Both allocations are uniquely owned by this exact structure.
    unsafe {
        super::fuya_string_free(result.json);
        if !result.bytes.is_null() {
            drop(Box::from_raw(slice_from_raw_parts_mut(
                result.bytes,
                result.len,
            )));
        }
    }
}
