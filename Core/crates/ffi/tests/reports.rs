#![allow(clippy::unwrap_used)]
//! Keep binary and legacy consumers in lockstep, including on rejection.
use fuyaffi::{
    FuyaSheetResult, fuya_report_call, fuya_sheet_free, fuya_skill_call, fuya_string_free,
};
use serde_json::{Value, json};
use std::ffi::CStr;

fn consume(r: FuyaSheetResult) -> (Value, Vec<u8>) {
    assert!(!r.json.is_null());
    let json = serde_json::from_slice(unsafe { CStr::from_ptr(r.json) }.to_bytes()).unwrap();
    assert_eq!(r.bytes.is_null(), r.len == 0);
    let bytes = if r.len == 0 {
        vec![]
    } else {
        unsafe { std::slice::from_raw_parts(r.bytes, r.len) }.to_vec()
    };
    unsafe { fuya_sheet_free(r) };
    (json, bytes)
}

fn report(request: &Value) -> (Value, Vec<u8>) {
    let input = request.to_string();
    consume(unsafe { fuya_report_call(input.as_ptr(), input.len()) })
}
fn legacy(request: &Value) -> Value {
    let input = request.to_string();
    let p = unsafe { fuya_skill_call(input.as_ptr().cast(), input.len()) };
    let json = serde_json::from_slice(unsafe { CStr::from_ptr(p) }.to_bytes()).unwrap();
    unsafe { fuya_string_free(p) };
    json
}

#[test]
fn same_content_without_hex_or_an_extra_projection() {
    for (op, text) in [
        (
            "todos",
            "# Design\n- [ ] Schedule pilot | Owner: Lee | Due: Jan 10, 2027",
        ),
        (
            "quotes",
            "Supplier: Lake\nItem,Qty,Unit price excl tax,Tax\nPens,2,USD 4,10%\nShipping: USD 12",
        ),
    ] {
        for export in [false, true] {
            let req = json!({"op":op,"materials":[{"name":"source.txt","text":text}],"export":export,"language":"en"});
            let (result, bytes) = report(&req);
            assert!(result["ok"].is_object());
            assert!(result["ok"].get("file").is_none());
            let mut old = legacy(&req);
            let file = old["ok"].as_object_mut().unwrap().remove("file").unwrap();
            assert_eq!(result, old);
            if export {
                assert!(bytes.starts_with(b"PK"));
                let mut hex = String::new();
                use std::fmt::Write;
                for b in bytes {
                    write!(hex, "{b:02x}").unwrap();
                }
                assert_eq!(file, hex);
            } else {
                assert!(bytes.is_empty());
                assert!(file.is_null());
            }
        }
    }
}

#[test]
fn invalid_requests_never_return_file_bytes() {
    for (ptr, len) in [
        (std::ptr::null(), 0),
        (std::ptr::null(), 1),
        (b"oops".as_ptr(), 4),
        (b"\xff".as_ptr(), 1),
        (b"".as_ptr(), usize::MAX),
    ] {
        let (reply, data) = consume(unsafe { fuya_report_call(ptr, len) });
        assert!(reply["error"].is_string());
        assert!(data.is_empty());
    }
    let (wrong, data) = report(&json!({"op":"parse","text":"Open Safari"}));
    assert!(wrong["error"].is_string());
    assert!(data.is_empty());
}

#[test]
fn limit_materials_and_cross_products_before_projection() {
    let mut quotes = String::from("Item,Qty,Unit price excl tax,Tax\n");
    for i in 0..1_025 {
        quotes.push_str(&format!("Pens{i},2,USD 4,10%\n"));
    }
    let suppliers: Vec<_> = (0..64).map(|i| json!({"name":format!("q{i}"),"text":quotes.lines().take(401).collect::<Vec<_>>().join("\n")})).collect();
    for req in [
        json!({"op":"quotes","materials":[{"name":"a.csv","text":quotes}]}),
        json!({"op":"quotes","materials":suppliers}),
        json!({"op":"todos","materials":[{"name":"m","text":"- [ ] Task\n".repeat(10_001)}]}),
        json!({"op":"todos","materials":[{"name":"m","text":"x".repeat(32_769)}]}),
        json!({"op":"todos","materials":[{"name":"m","text":format!("# {}\n{}", "A".repeat(16_000), "- [ ] Return\n".repeat(1_500))}]}),
    ] {
        let (result, bytes) = report(&req);
        assert_eq!(result["error"], "reportLimit");
        assert!(bytes.is_empty());
        assert_eq!(legacy(&req), result);
    }
}
