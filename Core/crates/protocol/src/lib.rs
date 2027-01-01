//! FuYao 协议类型：核心、平台与模型提供方之间的语义契约（见 `Docs/ENGINEERING.md`）。
//!
//! 本 crate 只定义数据与不变量，不含策略、I/O 或平台类型。

use serde::{Deserialize, Serialize};

pub mod codec;
pub mod golden;
mod types;

pub use codec::CodecError;
pub use types::*;

/// 协议主版本。不兼容变更升主版本；接收方遇到未知主版本必须返回错误。
pub const PROTOCOL_VERSION: u16 = 1;

/// 外层消息信封：所有跨边界消息带 `v`。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Envelope<T> {
    pub v: u16,
    pub body: T,
}

impl<T> Envelope<T> {
    pub fn new(body: T) -> Self {
        Self {
            v: PROTOCOL_VERSION,
            body,
        }
    }
}
