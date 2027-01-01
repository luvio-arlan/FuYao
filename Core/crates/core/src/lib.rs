//! 共享核心：确定性状态机。平台推事件，核心返回要执行的命令。
//!
//! 无 I/O、不读时钟、不生成随机数：时间只来自事件自带的 `ts`，所有异步结果按关联号匹配，
//! 迟到即丢弃。同一事件轨迹重放必得同一命令序列。

mod engine;
mod gate;
mod verify;

pub use engine::{Core, MAX_RETRIES, SNAPSHOT_SCHEMA, VERIFY_TIMEOUT_MS};
pub use gate::{classify, default_freshness_ms};
pub use verify::{Verdict, evaluate};
