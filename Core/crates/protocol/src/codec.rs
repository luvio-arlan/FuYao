//! 信封编解码：版本检查与错误上报。

use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::Value;

use crate::{Envelope, PROTOCOL_VERSION};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CodecError {
    Malformed(String),
    UnsupportedVersion(u16),
}

impl core::fmt::Display for CodecError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::Malformed(m) => write!(f, "malformed message: {m}"),
            Self::UnsupportedVersion(v) => write!(f, "unsupported protocol version {v}"),
        }
    }
}

impl core::error::Error for CodecError {}

/// 解码一条带版本信封的消息。未知主版本不得猜测，直接拒绝。
pub fn decode_envelope<T: DeserializeOwned>(input: &[u8]) -> Result<T, CodecError> {
    let envelope: Envelope<Value> =
        serde_json::from_slice(input).map_err(|e| CodecError::Malformed(e.to_string()))?;
    if envelope.v != PROTOCOL_VERSION {
        return Err(CodecError::UnsupportedVersion(envelope.v));
    }
    serde_json::from_value(envelope.body).map_err(|e| CodecError::Malformed(e.to_string()))
}

pub fn encode_envelope<T: Serialize>(body: &T) -> Result<Vec<u8>, CodecError> {
    serde_json::to_vec(&Envelope::new(body)).map_err(|e| CodecError::Malformed(e.to_string()))
}
