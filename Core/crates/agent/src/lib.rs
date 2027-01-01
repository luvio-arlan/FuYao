//! 智能体内核。平台推进来界面、文字和网络字节，内核给出下一步要发什么、要做什么。
//!
//! 不联网、不读时钟、不碰平台、见不到密钥。能不能做，仍由 `fuyacore` 的闸门说了算。

mod compact;
mod habit;
mod memory;
mod mode;
mod prompt;
mod scene;
mod session;
mod sse;
mod steps;
mod veil;
mod wire;

pub use habit::{Habit, Habits, Move};
pub use prompt::tools;
pub use scene::{Bound, Cost, Look, Raw, Scene, Snapshot, weigh};
pub use session::Agent;
pub use sse::Sse;
pub use steps::StepStream;
pub use veil::Veil;
pub use wire::{
    Call, Decoder, Dialect, Event, Outcome, Profile, Request, Stop, Tool, Turn, explain, request,
};
