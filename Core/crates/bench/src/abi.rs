//! 实验 A：Rust 核心经 C ABI 的调用开销。
//!
//! 口径：单线程，热身后连续调用 `fuya_core_submit_event` + `fuya_core_poll_commands`。
//! 报中位数、P95、P99 与均值（纳秒）。仅为调用开销，不含平台侧。

use std::ffi::{CStr, c_char};
use std::time::Instant;

use fuyaffi::{
    FUYA_OK, fuya_core_create, fuya_core_destroy, fuya_core_poll_commands, fuya_core_submit_event,
};

#[derive(Debug, Clone, Copy, serde::Serialize)]
pub struct LatencySummary {
    pub samples: usize,
    pub p50_ns: u64,
    pub p95_ns: u64,
    pub p99_ns: u64,
    pub mean_ns: f64,
    pub max_ns: u64,
}

pub fn summarize(mut xs: Vec<u64>) -> LatencySummary {
    xs.sort_unstable();
    let n = xs.len();
    if n == 0 {
        return LatencySummary {
            samples: 0,
            p50_ns: 0,
            p95_ns: 0,
            p99_ns: 0,
            mean_ns: 0.0,
            max_ns: 0,
        };
    }
    let at = |q: f64| -> u64 {
        #[expect(
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            clippy::cast_precision_loss
        )]
        let idx = ((q * n as f64).ceil() as usize)
            .saturating_sub(1)
            .min(n - 1);
        xs.get(idx).copied().unwrap_or(0)
    };
    #[expect(clippy::cast_precision_loss)]
    let mean = xs.iter().map(|&v| v as f64).sum::<f64>() / n as f64;
    LatencySummary {
        samples: n,
        p50_ns: at(0.50),
        p95_ns: at(0.95),
        p99_ns: at(0.99),
        mean_ns: mean,
        max_ns: xs.last().copied().unwrap_or(0),
    }
}

fn call_event(handle: *mut fuyaffi::FuyacoreHandle, json: &str) -> i32 {
    let mut err = [0 as c_char; 256];
    // SAFETY: handle 来自 create；json 与缓冲区在调用期间有效。
    unsafe {
        fuya_core_submit_event(
            handle,
            json.as_ptr().cast(),
            json.len(),
            err.as_mut_ptr(),
            err.len(),
        )
    }
}

fn poll_into(handle: *mut fuyaffi::FuyacoreHandle, buf: &mut Vec<u8>) -> i32 {
    let len = buf.len();
    // SAFETY: buf 至少 len 字节可写。
    let needed = unsafe { fuya_core_poll_commands(handle, buf.as_mut_ptr().cast(), len) };
    if needed > 0 {
        #[expect(clippy::cast_sign_loss)]
        let need = needed as usize;
        if need > len {
            buf.resize(need, 0);
            // SAFETY: 扩容后缓冲区够大。
            unsafe { fuya_core_poll_commands(handle, buf.as_mut_ptr().cast(), buf.len()) };
        }
    }
    needed
}

/// 运行 ABI 开销实验。`iters` 次完整往返（提交用户输入 + 拉取命令）。
pub fn run(iters: usize) -> Result<LatencySummary, String> {
    let mut buf = vec![0u8; 64 * 1024];
    // SAFETY: create 返回有效句柄或空指针；非空时由本函数 destroy。
    let handle = fuya_core_create();
    if handle.is_null() {
        return Err("fuya_core_create returned null".into());
    }
    let start = r#"{"v":1,"body":{"type":"startTask","taskId":"t-abi","ts":0}}"#;
    if call_event(handle, start) != FUYA_OK {
        // SAFETY: handle 有效。
        unsafe { fuya_core_destroy(handle) };
        return Err("start_task rejected".into());
    }
    let _ = poll_into(handle, &mut buf);

    let mut samples = Vec::with_capacity(iters);
    for i in 0..iters {
        let ev = format!(
            r#"{{"v":1,"body":{{"type":"userInput","taskId":"t-abi","input":{{"text":"打开日历和备忘录 {i}","source":"voice","ts":{}}}}}}}"#,
            1_000 + i as u64
        );
        let t0 = Instant::now();
        let rc = call_event(handle, &ev);
        let rc2 = poll_into(handle, &mut buf);
        let dt = t0.elapsed().as_nanos();
        if rc != FUYA_OK || rc2 <= 0 {
            // SAFETY: handle 有效。
            unsafe { fuya_core_destroy(handle) };
            return Err(format!("roundtrip failed at {i}: rc={rc} poll={rc2}"));
        }
        samples.push(u64::try_from(dt).unwrap_or(u64::MAX));
    }
    // 验证拉回的是合法 JSON 数组
    let cstr_ok = {
        let n = poll_into(handle, &mut buf);
        if n > 0 {
            // SAFETY: poll 写入 NUL 结尾；缓冲区有效。
            unsafe { CStr::from_ptr(buf.as_ptr().cast()) }
                .to_str()
                .is_ok_and(|s| s == "[]")
        } else {
            true
        }
    };
    // SAFETY: handle 有效且不再使用。
    unsafe { fuya_core_destroy(handle) };
    if !cstr_ok {
        return Err("poll did not drain commands".into());
    }
    Ok(summarize(samples))
}
