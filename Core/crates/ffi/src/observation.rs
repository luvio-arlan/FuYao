//! Optional in-process observation bridge. Little-endian lengths precede
//! borrowed UTF-8 slices, no nested pointers or struct layout assumptions.
//! Finish checking the entire frame before mutating the agent.
use crate::{FuyaAgentHandle, agent_reply};
use fuyaagent::{Raw, Snapshot};
use fuyaprotocol::SceneSample;
use std::ffi::c_char;

const MAX_FRAME: usize = 32 * 1024 * 1024;
const MAX_STRING: usize = 1_048_576;
const MAX_ITEMS: usize = 65_536;

struct Reader<'a>(&'a [u8]);
impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let (front, tail) = self.0.split_at_checked(n)?;
        self.0 = tail;
        Some(front)
    }

    fn byte(&mut self) -> Option<u8> {
        self.take(1)?.first().copied()
    }

    fn long(&mut self) -> Option<u64> {
        Some(u64::from_le_bytes(self.take(8)?.try_into().ok()?))
    }

    fn integer(&mut self) -> Option<usize> {
        let n = u32::from_le_bytes(self.take(4)?.try_into().ok()?);
        usize::try_from(n).ok()
    }

    fn string(&mut self) -> Option<String> {
        let n = self.integer()?;
        if n > MAX_STRING {
            return None;
        }
        Some(std::str::from_utf8(self.take(n)?).ok()?.to_owned())
    }
}

fn parse(bytes: &[u8]) -> Option<(Snapshot, String, Option<SceneSample>)> {
    let mut input = Reader(bytes);
    let sampled = match input.take(4)? {
        b"FYO1" => false,
        b"FYO2" => true,
        _ => return None,
    };
    let count = input.integer()?;
    let partial = match input.byte()? {
        0 => false,
        1 => true,
        _ => return None,
    };
    let app = input.string()?;
    let window = input.string()?;
    let key = input.string()?;
    if count > MAX_ITEMS || count > input.0.len() / 9 {
        return None;
    }
    let mut elements = Vec::with_capacity(count);
    for i in 0..count {
        let parent = input.integer()?;
        let bits = input.byte()?;
        if parent > i || bits & !0x7f != 0 {
            return None;
        }
        let mut node = Raw {
            parent: parent.checked_sub(1),
            enabled: bits & 1 != 0,
            press: bits & 2 != 0,
            edit: bits & 4 != 0,
            focused: bits & 8 != 0,
            secret: bits & 16 != 0,
            shown: bits & 32 != 0,
            role: input.string()?,
            ..Default::default()
        };
        if node.shown && !node.secret {
            node.label = input.string()?;
            node.value = input.string()?;
            node.ident = input.string()?;
        }
        if bits & 64 != 0 {
            let mut place = [0u16; 4];
            for slot in &mut place {
                let n = u16::from_le_bytes(input.take(2)?.try_into().ok()?);
                if n > 1000 {
                    return None;
                }
                *slot = n;
            }
            node.place = Some(place);
        }
        elements.push(node);
    }
    let sample = if sampled {
        Some(SceneSample {
            frame_id: input.long()?,
            captured_at: input.long()?,
            instance: input.long()?,
            focus_epoch: input.long()?,
            mask_rev: u32::from_le_bytes(input.take(4)?.try_into().ok()?),
            window_id: key.clone(),
        })
    } else {
        None
    };
    if !input.0.is_empty() {
        return None;
    }
    Some((
        Snapshot {
            app,
            window,
            elements,
            partial,
        },
        key,
        sample,
    ))
}

/// Accept one bounded FYO1 or FYO2 observation and return the usual JSON envelope.
///
/// # Safety
/// The handle is null or live and exclusively held by this caller. For
/// 1..=MAX_FRAME bytes ptr is null or readable until this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_agent_observe(
    handle: *mut FuyaAgentHandle,
    ptr: *const u8,
    len: usize,
) -> *mut c_char {
    agent_reply(handle, |agent| {
        const INVALID: &str = r#"{"error":"invalid_observation"}"#;
        if ptr.is_null() || !(1..=MAX_FRAME).contains(&len) {
            return INVALID.to_owned();
        }
        // SAFETY: len is bounded and the caller lends a readable byte slice.
        let bytes = unsafe { std::slice::from_raw_parts(ptr, len) };
        let Some((snapshot, key, sample)) = parse(bytes) else {
            return INVALID.to_owned();
        };
        match sample {
            None => serde_json::json!({"ok":agent.observe(&snapshot,key)}),
            Some(s) => match agent.observe_sample(&snapshot, s) {
                Ok(value) => serde_json::json!({"ok":value}),
                Err(e) => serde_json::json!({"error":e}),
            },
        }
        .to_string()
    })
}
