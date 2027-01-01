//! 窄 C ABI：十余个入口，JSON 负载承载版本化消息。
//!
//! 约定：
//! - 所有句柄与返回的字符串或表格结果由调用方按对应释放接口销毁，核心不回调平台。
//! - 状态机输出写入调用方缓冲区，返回所需字节数（含结尾 NUL）。缓冲区不足时不改写，
//!   调用方据此扩容重试。
//! - 任何入口都不 panic：内部错误转为返回码与错误信息。

mod observation;
pub use observation::fuya_agent_observe;
mod sheet;
mod skills;
pub use sheet::{FuyaSheetResult, fuya_sheet_call, fuya_sheet_free};
pub use skills::fuya_report_call;

use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};

use fuyacore::Core;
use fuyaprotocol::{CoreCommand, CoreEvent, PROTOCOL_VERSION, codec};

/// 成功。
pub const FUYA_OK: i32 = 0;
/// 输入为空或非 UTF-8。
pub const FUYA_ERR_INPUT: i32 = -1;
/// 事件无法解码或违反状态机约定。
pub const FUYA_ERR_EVENT: i32 = -2;
/// 未预期内部错误。
pub const FUYA_ERR_INTERNAL: i32 = -5;
/// 句柄为空或已销毁。
pub const FUYA_ERR_HANDLE: i32 = -4;

/// ABI 版本号：主版本 * 10000 + 次版本。
pub const FUYA_ABI_VERSION: u32 = 1_0005;

/// 不透明核心句柄。
pub struct FuyacoreHandle {
    core: Core,
    last_error: String,
}

fn handle_ref<'a>(handle: *mut FuyacoreHandle) -> Option<&'a mut FuyacoreHandle> {
    // SAFETY: 非空指针由本库 `fuya_core_create` 返回，并在 `fuya_core_destroy` 后不再使用。
    if handle.is_null() {
        None
    } else {
        Some(unsafe { &mut *handle })
    }
}

fn read_input(ptr: *const c_char, len: usize) -> Result<String, i32> {
    if ptr.is_null() && len > 0 {
        return Err(FUYA_ERR_INPUT);
    }
    if len == 0 {
        return Ok(String::new());
    }
    // SAFETY: 调用方保证 `ptr` 指向 `len` 字节可读内存。
    let bytes = unsafe { std::slice::from_raw_parts(ptr.cast::<u8>(), len) };
    std::str::from_utf8(bytes)
        .map(str::to_owned)
        .map_err(|_| FUYA_ERR_INPUT)
}

fn write_output(out: *mut c_char, cap: usize, data: &str) -> i32 {
    // 需要 n 字节 + NUL 结尾。
    let needed = data.len().saturating_add(1);
    if out.is_null() || cap < needed {
        return i32::try_from(needed).unwrap_or(i32::MAX);
    }
    // SAFETY: 调用方保证 `out` 至少 `cap` 字节可写。
    unsafe {
        std::ptr::copy_nonoverlapping(data.as_ptr(), out.cast::<u8>(), data.len());
        *out.add(data.len()) = 0;
    }
    i32::try_from(needed).unwrap_or(i32::MAX)
}

fn copy_error(
    handle: Option<&mut FuyacoreHandle>,
    err_out: *mut c_char,
    err_cap: usize,
    msg: &str,
) {
    if let Some(h) = handle {
        h.last_error = msg.to_owned();
    }
    let _ = write_output(err_out, err_cap, msg);
}

fn with_handle<F>(handle: *mut FuyacoreHandle, f: F) -> i32
where
    F: FnOnce(&mut FuyacoreHandle) -> Result<String, (i32, String)>,
{
    let result = catch_unwind(AssertUnwindSafe(|| match handle_ref(handle) {
        None => Err((FUYA_ERR_HANDLE, "null or invalid handle".to_owned())),
        Some(h) => f(h),
    }));
    match result {
        Ok(Ok(_)) => FUYA_OK,
        Ok(Err((code, _))) => code,
        Err(_) => FUYA_ERR_INTERNAL,
    }
}

/// 创建核心实例。失败返回空指针。
#[unsafe(no_mangle)]
pub extern "C" fn fuya_core_create() -> *mut FuyacoreHandle {
    match catch_unwind(|| {
        Box::into_raw(Box::new(FuyacoreHandle {
            core: Core::new(),
            last_error: String::new(),
        }))
    }) {
        Ok(p) => p,
        Err(_) => std::ptr::null_mut(),
    }
}

/// 销毁核心实例；空指针安全。
///
/// # Safety
/// `handle` 必须来自 `fuya_core_create` 且尚未销毁。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_destroy(handle: *mut FuyacoreHandle) {
    if handle.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 前置条件由调用方保证。
        drop(unsafe { Box::from_raw(handle) });
    }));
}

/// 写入 ABI 与协议版本，形如 `{"abi":10000,"protocol":1}`。返回写入所需字节数（含 NUL）。
///
/// # Safety
/// `out` 可空；非空时须指向 `cap` 字节可写内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_version(out: *mut c_char, cap: usize) -> i32 {
    let data = format!("{{\"abi\":{FUYA_ABI_VERSION},\"protocol\":{PROTOCOL_VERSION}}}");
    write_output(out, cap, &data)
}

/// 提交一条 `CoreEvent`（JSON 信封）。返回码见 `FUYA_*`；错误详情写入 `err_out`。
///
/// # Safety
/// `event_ptr` 指向 `event_len` 字节；`err_out` 可空。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_submit_event(
    handle: *mut FuyacoreHandle,
    event_ptr: *const c_char,
    event_len: usize,
    err_out: *mut c_char,
    err_cap: usize,
) -> i32 {
    // SAFETY: 前置条件由调用方保证。
    let input = match read_input(event_ptr, event_len) {
        Ok(s) => s,
        Err(code) => {
            copy_error(handle_ref(handle), err_out, err_cap, "invalid input bytes");
            return code;
        }
    };
    let parsed: Result<CoreEvent, codec::CodecError> = codec::decode_envelope(input.as_bytes());
    let event = match parsed {
        Ok(e) => e,
        Err(e) => {
            copy_error(handle_ref(handle), err_out, err_cap, &e.to_string());
            return FUYA_ERR_EVENT;
        }
    };
    let mut err_msg = String::new();
    let code = with_handle(handle, |h| {
        // apply 会以返回值交出本次命令并从缓冲取出；先放回原缓冲，再把新命令按序接在后面。
        let earlier = h.core.poll_commands();
        let fresh = h.core.apply(event.clone()).map_err(|e| {
            err_msg = e.clone();
            (FUYA_ERR_EVENT, e)
        })?;
        h.core.requeue(earlier.into_iter().chain(fresh).collect());
        Ok(String::new())
    });
    if code != FUYA_OK {
        copy_error(handle_ref(handle), err_out, err_cap, &err_msg);
    } else {
        copy_error(handle_ref(handle), err_out, err_cap, "");
    }
    code
}

/// 拉取自上次调用以来的全部命令（JSON 数组）。
///
/// 返回值：正数为写入字节数（含 NUL）；负数（`FUYA_ERR_*`）为错误。
/// 若 `out` 为空或 `cap` 不足，返回所需字节数且不写入。
///
/// # Safety
/// `out` 可空；非空时须指向 `cap` 字节可写内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_poll_commands(
    handle: *mut FuyacoreHandle,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    let Some(h) = handle_ref(handle) else {
        return FUYA_ERR_HANDLE;
    };
    let peeked: Vec<CoreCommand> = match catch_unwind(AssertUnwindSafe(|| h.core.peek_commands())) {
        Ok(c) => c,
        Err(_) => return FUYA_ERR_INTERNAL,
    };
    let data = match serde_json::to_string(&peeked) {
        Ok(s) => s,
        Err(_) => return FUYA_ERR_INTERNAL,
    };
    if out.is_null() || cap < data.len().saturating_add(1) {
        return i32::try_from(data.len().saturating_add(1)).unwrap_or(i32::MAX);
    }
    // 缓冲区够大才真正出队，避免协商失败时丢命令。
    let cmds = match catch_unwind(AssertUnwindSafe(|| h.core.poll_commands())) {
        Ok(c) => c,
        Err(_) => return FUYA_ERR_INTERNAL,
    };
    let data = match serde_json::to_string(&cmds) {
        Ok(s) => s,
        Err(_) => return FUYA_ERR_INTERNAL,
    };
    write_output(out, cap, &data)
}

/// 导出快照（JSON）。用于崩溃恢复。
///
/// 返回值同 `fuya_core_poll_commands`。
///
/// # Safety
/// `out` 可空；非空时须指向 `cap` 字节可写内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_snapshot(
    handle: *mut FuyacoreHandle,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    let Some(h) = handle_ref(handle) else {
        return FUYA_ERR_HANDLE;
    };
    let data = match h.core.snapshot() {
        Ok(bytes) => match String::from_utf8(bytes) {
            Ok(s) => s,
            Err(_) => return FUYA_ERR_INTERNAL,
        },
        Err(_) => return FUYA_ERR_INTERNAL,
    };
    if out.is_null() || cap < data.len().saturating_add(1) {
        return i32::try_from(data.len().saturating_add(1)).unwrap_or(i32::MAX);
    }
    write_output(out, cap, &data)
}

/// 从快照恢复并返回新句柄；失败返回空指针。
///
/// # Safety
/// `snap_ptr` 指向 `snap_len` 字节。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_restore(
    snap_ptr: *const c_char,
    snap_len: usize,
) -> *mut FuyacoreHandle {
    // SAFETY: 前置条件由调用方保证。
    let Ok(input) = read_input(snap_ptr, snap_len) else {
        return std::ptr::null_mut();
    };
    match catch_unwind(|| Core::restore(input.as_bytes())) {
        Ok(Ok(core)) => Box::into_raw(Box::new(FuyacoreHandle {
            core,
            last_error: String::new(),
        })),
        _ => std::ptr::null_mut(),
    }
}

/// 读取最近一次错误信息（写入 `out`）。返回写入所需字节数（含 NUL）。
///
/// # Safety
/// `out` 可空；非空时须指向 `cap` 字节可写内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_last_error(
    handle: *mut FuyacoreHandle,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    let Some(h) = handle_ref(handle) else {
        return 0;
    };
    write_output(out, cap, &h.last_error)
}

/// 便捷入口：以 UTF-8 C 字符串提交事件。
///
/// # Safety
/// `event_cstr` 须为 NUL 结尾的 UTF-8 字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_core_submit_event_cstr(
    handle: *mut FuyacoreHandle,
    event_cstr: *const c_char,
    err_out: *mut c_char,
    err_cap: usize,
) -> i32 {
    if event_cstr.is_null() {
        copy_error(handle_ref(handle), err_out, err_cap, "null event");
        return FUYA_ERR_INPUT;
    }
    // SAFETY: 前置条件由调用方保证 NUL 结尾。
    let Ok(s) = unsafe { CStr::from_ptr(event_cstr) }.to_str() else {
        copy_error(handle_ref(handle), err_out, err_cap, "event is not UTF-8");
        return FUYA_ERR_INPUT;
    };
    // SAFETY: 转发给已验证的入口。
    unsafe { fuya_core_submit_event(handle, s.as_ptr().cast(), s.len(), err_out, err_cap) }
}

/// 无状态技能调用：中文快路、报价与待办的读取、投影和导出。
///
/// 输入为 `{"op":..., ...}`，返回 `{"ok":...}` 或 `{"error":"..."}`。
/// 返回的字符串由本库分配，用 `fuya_string_free` 释放；仅内存耗尽等内部错误时返回空指针。
///
/// # Safety
/// `ptr` 指向 `len` 字节可读内存。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_skill_call(ptr: *const c_char, len: usize) -> *mut c_char {
    if len > skills::MAX_REQUEST {
        return CString::new(r#"{"error":"reportLimit"}"#)
            .map_or(std::ptr::null_mut(), CString::into_raw);
    }
    let reply = match read_input(ptr, len) {
        Ok(s) => catch_unwind(|| skills::call(&s))
            .unwrap_or_else(|_| r#"{"error":"internal"}"#.to_owned()),
        Err(_) => r#"{"error":"invalid input bytes"}"#.to_owned(),
    };
    CString::new(reply).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// 释放 `fuya_skill_call` 返回的字符串；空指针安全。
///
/// # Safety
/// `s` 必须来自 `fuya_skill_call` 且尚未释放。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_string_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: 前置条件由调用方保证。
        drop(unsafe { CString::from_raw(s) });
    }
}

/// 不透明的智能体句柄：一次任务的对话、界面、代号表与学会的做法。
pub struct FuyaAgentHandle {
    agent: fuyaagent::Agent,
}

/// 创建智能体。它只算不做：不联网、不碰文件、也见不到密钥。
#[unsafe(no_mangle)]
pub extern "C" fn fuya_agent_create() -> *mut FuyaAgentHandle {
    catch_unwind(|| {
        Box::into_raw(Box::new(FuyaAgentHandle {
            agent: fuyaagent::Agent::new(),
        }))
    })
    .unwrap_or(std::ptr::null_mut())
}

/// 复制一份一模一样的智能体，各用各的。空指针返回空指针。
///
/// # Safety
/// `handle` 必须来自 `fuya_agent_create` 或 `fuya_agent_fork`，尚未销毁，且不被并发使用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_agent_fork(handle: *const FuyaAgentHandle) -> *mut FuyaAgentHandle {
    // SAFETY: 前置条件由调用方保证。
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return std::ptr::null_mut();
    };
    catch_unwind(AssertUnwindSafe(|| {
        Box::into_raw(Box::new(FuyaAgentHandle {
            agent: h.agent.fork(),
        }))
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// 销毁智能体；空指针安全。
///
/// # Safety
/// `handle` 必须来自 `fuya_agent_create` 且尚未销毁。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_agent_destroy(handle: *mut FuyaAgentHandle) {
    if !handle.is_null() {
        // SAFETY: 前置条件由调用方保证。
        drop(unsafe { Box::from_raw(handle) });
    }
}

fn agent_reply(
    handle: *mut FuyaAgentHandle,
    run: impl FnOnce(&mut fuyaagent::Agent) -> String,
) -> *mut c_char {
    // SAFETY: 非空指针由 `fuya_agent_create` 返回，且调用方保证同一时刻只有一个线程在用。
    let reply = match unsafe { handle.as_mut() } {
        Some(h) => catch_unwind(AssertUnwindSafe(|| run(&mut h.agent)))
            .unwrap_or_else(|_| r#"{"error":"internal"}"#.to_owned()),
        None => r#"{"error":"no agent"}"#.to_owned(),
    };
    CString::new(reply).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// 一次操作，JSON 进出：`{"op":…}` → `{"ok":…}` 或 `{"error":…}`。用 `fuya_string_free` 释放返回值。
///
/// # Safety
/// `ptr` 指向 `len` 字节可读内存；`handle` 有效且不被并发使用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_agent_call(
    handle: *mut FuyaAgentHandle,
    ptr: *const c_char,
    len: usize,
) -> *mut c_char {
    match read_input(ptr, len) {
        Ok(s) => agent_reply(handle, |a| a.call(&s)),
        Err(_) => agent_reply(handle, |_| r#"{"error":"invalid input bytes"}"#.to_owned()),
    }
}

/// 把网络收到的字节原样送进来，任意切分都可以，返回事件数组。用 `fuya_string_free` 释放返回值。
///
/// # Safety
/// 同 `fuya_agent_call`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_agent_feed(
    handle: *mut FuyaAgentHandle,
    ptr: *const c_char,
    len: usize,
) -> *mut c_char {
    let bytes: &[u8] = if ptr.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: 前置条件由调用方保证。
        unsafe { std::slice::from_raw_parts(ptr.cast(), len) }
    };
    agent_reply(handle, |a| a.feed(bytes))
}
