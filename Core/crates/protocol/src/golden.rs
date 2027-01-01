//! 黄金样例与确定性哈希工具。
//!
//! 协议样例存放于 `fixtures/protocol/`，与代码同版本演进：改契约必须同时改样例与测试。

#[cfg(any(test, feature = "test-support"))]
use serde::Serialize;
#[cfg(any(test, feature = "test-support"))]
use serde::de::DeserializeOwned;

/// 确定性 FNV-1a 64 位哈希，十六进制小写。只用于载荷指纹与样例，不作密码学用途。
pub fn fnv1a_hex(bytes: &[u8]) -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for b in bytes {
        hash ^= u64::from(*b);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    format!("{hash:016x}")
}

/// 校验某条类型样例与 `fixtures/protocol/<file>` 逐字节一致（规范化 JSON + 换行）。
#[cfg(any(test, feature = "test-support"))]
#[allow(clippy::panic, clippy::expect_used)]
pub fn assert_matches_fixture<T: Serialize + DeserializeOwned>(fixture: &str) {
    let path = fixture_path(fixture);
    let raw = std::fs::read_to_string(&path)
        .unwrap_or_else(|e| panic!("fixture {} unreadable: {e}", path.display()));
    let parsed: T = serde_json::from_str(&raw)
        .unwrap_or_else(|e| panic!("fixture {} does not decode: {e}", path.display()));
    let canonical = serde_json::to_string_pretty(&parsed).expect("serializable");
    let on_disk = raw.trim_end();
    assert_eq!(
        canonical,
        on_disk,
        "fixture {} drifted from the protocol types; update sample together with the contract",
        path.display()
    );
}

/// `fixtures/` 目录，按编译期 crate 位置解析：`Core/crates/protocol` → 仓库根 `fixtures`。
pub fn fixture_path(name: &str) -> std::path::PathBuf {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../fixtures");
    root.join(name)
}
