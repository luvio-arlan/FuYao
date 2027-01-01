//! 核心数据类型与命令。规则见 `Docs/ENGINEERING.md`。

use serde::{Deserialize, Serialize};

/// 任务标识（UUID 字符串）。
pub type TaskId = String;
/// 指令版本号，任务内递增。
pub type InstrRev = u64;
/// 观察序号。
pub type ObsSeq = u64;
/// 异步关联号。
pub type CorrId = u64;
/// 单调时间戳，单位毫秒。由平台采集侧给出，核心不读时钟。
pub type MonoMs = u64;

// ───────────────────────────── 用户输入 ─────────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InputSource {
    Voice,
    Keyboard,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UserInput {
    pub text: Option<String>,
    pub source: InputSource,
    pub ts: MonoMs,
}

// ───────────────────────────── 观察 ─────────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Scope {
    Full,
    Window,
    Roi,
    ElementSubtree,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Element {
    pub id: String,
    pub role: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subrole: Option<String>,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    pub enabled: bool,
    pub actions: Vec<String>,
    pub bounds: Rect,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
    pub depth: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Completeness {
    Complete,
    Partial,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SemanticTree {
    pub elements: Vec<Element>,
    pub completeness: Completeness,
    /// 已覆盖范围（如 `"window:42"`、`"roi:10,20,300,200"`、元素 id 前缀）。
    pub covers: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Observation {
    pub seq: ObsSeq,
    pub captured_at: MonoMs,
    pub focus_epoch: u64,
    pub app_id: String,
    pub window_id: String,
    pub scope: Scope,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tree: Option<SemanticTree>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub frame_digest: Option<String>,
}

// ───────────────────────────── 回执与效果信号 ─────────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReceiptStatus {
    Accepted,
    Rejected,
    Uncertain,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlatformReceipt {
    pub corr_id: CorrId,
    pub action_id: String,
    pub status: ReceiptStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    /// 平台能给出的撤销方式；没有则如实记为不可撤销。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub undo_kind: Option<String>,
    pub ts: MonoMs,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EffectSignal {
    pub action_id: String,
    pub kind: EffectKind,
    /// 观察栅栏给出的证据（由核心按 `expected_effect` 判定）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub observed: Option<Observation>,
    /// 明确表示效果不成立的失败证据。
    #[serde(default)]
    pub violated: bool,
    pub ts: MonoMs,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EffectKind {
    AxNotify,
    ValueReadback,
    FrameDigest,
    Timeout,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PermissionChange {
    pub capability: String,
    pub granted: bool,
    pub ts: MonoMs,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TimerFired {
    pub timer_id: u64,
    pub ts: MonoMs,
}

/// 仅在进程内流转的采样票据。窗口键是本次宿主会话内的代号，不含标题或路径。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SceneSample {
    pub frame_id: u64,
    pub captured_at: MonoMs,
    pub instance: u64,
    pub focus_epoch: u64,
    pub mask_rev: u32,
    pub window_id: String,
}

impl SceneSample {
    pub fn valid(&self) -> bool {
        self.frame_id > 0
            && self.captured_at > 0
            && self.instance > 0
            && self.focus_epoch > 0
            && self.mask_rev == 1
            && (1..=128).contains(&self.window_id.len())
            && self
                .window_id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    }

    pub fn follows(&self, old: &Self) -> bool {
        self.frame_id > old.frame_id && self.captured_at >= old.captured_at
    }
}

/// 仅供本机传递。object_id 是宿主持有的活对象的临时代号，不能用模型控件编号替代。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SceneAnchor {
    pub sample: SceneSample,
    pub object_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SceneBinding {
    pub source: SceneAnchor,
    pub live: SceneAnchor,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ControlPermit {
    pub task_id: TaskId,
    pub instr_rev: InstrRev,
    pub epoch: u64,
    pub action_id: String,
    pub corr_id: CorrId,
    pub payload_hash: String,
    pub issued_at: MonoMs,
    pub expires_at: MonoMs,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor: Option<SceneAnchor>,
}

// ───────────────────────────── 动作意图 ─────────────────────────────

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Basis {
    pub obs_seq: ObsSeq,
    pub instr_rev: InstrRev,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TargetKind {
    Element,
    Point,
    App,
    Window,
    File,
    Url,
    Selection,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Target {
    pub kind: TargetKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub r#ref: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub role: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub point: Option<Rect>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActionIntent {
    pub id: String,
    pub task_id: TaskId,
    pub instr_rev: InstrRev,
    /// 动词，如 click / type / press_key / scroll / set_value / open_app / send / delete。
    pub verb: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target: Option<Target>,
    /// 动词专属参数（字符串到字符串），如 `text`、`direction`、`amount`、`destination`。
    #[serde(default)]
    pub params: std::collections::BTreeMap<String, String>,
    /// 可核验的谓词，如 `element_value("e3") == "X"`、`app_frontmost("com.apple.Notes")`。
    pub expected_effect: String,
    /// 提供方提示，仅供参考；分类权归核心。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub risk_hint: Option<RiskClass>,
    pub basis: Basis,
}

impl ActionIntent {
    /// 载荷哈希：确认、失效判断与幂等键都基于它。
    /// 排除 `id`（同一意图的重试沿用载荷）以外的易变元数据；包含对象、参数、动词、预期效果。
    pub fn payload_hash(&self) -> String {
        crate::golden::fnv1a_hex(&self.payload_bytes())
    }

    pub fn payload_bytes(&self) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(self.verb.as_bytes());
        out.push(0x1f);
        if let Some(t) = &self.target {
            out.extend_from_slice(t.kind.as_str().as_bytes());
            out.push(0x1f);
            for field in [&t.r#ref, &t.label, &t.role, &t.app_id] {
                if let Some(v) = field {
                    out.extend_from_slice(v.as_bytes());
                }
                out.push(0x1e);
            }
            if let Some(p) = &t.point {
                out.extend_from_slice(format!("{}:{}:{}:{}", p.x, p.y, p.w, p.h).as_bytes());
            }
            out.push(0x1f);
        }
        for (k, v) in &self.params {
            out.extend_from_slice(k.as_bytes());
            out.push(0x1d);
            out.extend_from_slice(v.as_bytes());
            out.push(0x1e);
        }
        out.push(0x1f);
        out.extend_from_slice(self.expected_effect.as_bytes());
        out
    }
}

impl TargetKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Element => "element",
            Self::Point => "point",
            Self::App => "app",
            Self::Window => "window",
            Self::File => "file",
            Self::Url => "url",
            Self::Selection => "selection",
        }
    }
}

// ───────────────────────────── 核心事件 ─────────────────────────────

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum CoreEvent {
    /// 严格宿主选择独立事件名。旧核心不认识时不能悄悄退回普通派发。
    StartControl {
        task_id: TaskId,
        version: u32,
        ts: MonoMs,
    },
    /// 领取一次执行权。原样比对宿主将执行的动作，成功由同步提交的返回值表示。
    ClaimControl {
        task_id: TaskId,
        permit: Box<ControlPermit>,
        payload: Box<CoreCommand>,
        ts: MonoMs,
    },
    SceneProposal {
        task_id: TaskId,
        intent: Box<ActionIntent>,
        observation: Box<Observation>,
        binding: Box<SceneBinding>,
        ts: MonoMs,
    },
    /// 用户允许的瞬间重新读同一对象。取消仍走 ConfirmReply(false)。
    ConfirmScene {
        task_id: TaskId,
        action_id: String,
        confirm_hash: String,
        live: Box<SceneAnchor>,
        observation: Box<Observation>,
        ts: MonoMs,
    },
    SceneEffect {
        task_id: TaskId,
        corr_id: CorrId,
        instr_rev: InstrRev,
        anchor: Box<SceneAnchor>,
        signal: Box<EffectSignal>,
    },
    StartTask {
        task_id: TaskId,
        ts: MonoMs,
    },
    UserInput {
        task_id: TaskId,
        input: UserInput,
    },
    /// 用户显式叫停。与普通输入分开，因为它享有最高调度优先级。
    Cancel {
        task_id: TaskId,
        ts: MonoMs,
    },
    Observation {
        task_id: TaskId,
        observation: Observation,
    },
    /// 提供方（含本地快路）提交的动作意图。`ts` 为平台提交时的单调时钟，用于点目标新鲜度判定。
    Proposal {
        task_id: TaskId,
        intent: ActionIntent,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        ts: Option<MonoMs>,
    },
    /// 用户在确认面板对某次确认的答复。`confirm_hash` 必须与请求绑定的一致。
    ConfirmReply {
        task_id: TaskId,
        action_id: String,
        confirm_hash: String,
        approved: bool,
        ts: MonoMs,
    },
    PlatformReceipt {
        task_id: TaskId,
        receipt: PlatformReceipt,
    },
    EffectSignal {
        task_id: TaskId,
        signal: EffectSignal,
    },
    PermissionChange {
        task_id: TaskId,
        change: PermissionChange,
    },
    /// 提供方声明「这一版指令没有更多动作了」。只是申报：核心等全部动作核验落定后才出报告。
    Claim {
        task_id: TaskId,
        instr_rev: InstrRev,
        ts: MonoMs,
    },
    TimerFired {
        task_id: TaskId,
        timer: TimerFired,
    },
}

// ───────────────────────────── 核心命令 ─────────────────────────────

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum CoreCommand {
    /// 只有实现该命令的宿主才可消费内层动作。旧解码器不得将其识别成 dispatch。
    ControlDispatch {
        permit: Box<ControlPermit>,
        dispatch: Box<CoreCommand>,
    },
    RequestObservation {
        scope: Scope,
        priority: u8,
        reason: String,
    },
    Dispatch {
        action_id: String,
        /// 已过闸的动词；平台据此选择绑定方式，不再自行推断。
        verb: String,
        bound_target: Target,
        params: std::collections::BTreeMap<String, String>,
        corr_id: CorrId,
        mode: DispatchMode,
        /// 平台应回读并交回证据的效果谓词。
        expected_effect: String,
    },
    Cancel {
        scope: CancelScope,
        reason: String,
    },
    AskUser {
        kind: AskKind,
        payload: serde_json::Value,
    },
    ScheduleTimer {
        timer_id: u64,
        fire_at: MonoMs,
        purpose: String,
    },
    EmitUI {
        view: ViewKind,
        payload: serde_json::Value,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DispatchMode {
    Background,
    Foreground,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum CancelScope {
    Corr { corr_id: CorrId },
    Action { action_id: String },
    All,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AskKind {
    Confirm,
    Disambiguate,
    Permission,
    Report,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ViewKind {
    Transcript,
    Preview,
    Progress,
    Report,
}

// ───────────────────────────── 风险、闸门、原因码 ─────────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RiskClass {
    Read,
    Navigate,
    Reversible,
    Irreversible,
    Destructive,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GateOutcome {
    Allow,
    Confirm,
    Deny,
    Rebind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Resolution {
    Confirm,
    PickOtherTarget,
    OpenPermission,
    Reobserve,
    Escalate,
}

/// 稳定原因码，只供程序判断，不直接给用户看。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReasonCode {
    StaleInstruction,
    StaleObservation,
    TargetMoved,
    TargetNotFound,
    TargetAmbiguous,
    TargetOccluded,
    ElementDisabled,
    PermissionDenied,
    UnsupportedCapability,
    AppBusy,
    ConfirmationRequired,
    ConfirmationExpired,
    PayloadChanged,
    ResultUncertain,
    VerificationFailed,
    VerificationTimeout,
    PolicyDenied,
    ProviderUnavailable,
    ConsentRequired,
    Cancelled,
    NotCoveredByObservation,
    Allowed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GateDecision {
    pub action_id: String,
    pub outcome: GateOutcome,
    pub reason_code: ReasonCode,
    pub reasons: Vec<String>,
    pub resolutions: Vec<Resolution>,
    pub risk_class: RiskClass,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub confirm_hash: Option<String>,
}

// ───────────────────────────── 动作生命周期 ─────────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActionStatus {
    Proposed,
    Ready,
    Approved,
    Dispatched,
    Committed,
    NeedsReview,
    Uncertain,
    Failed,
    Aborted,
}

impl ActionStatus {
    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            Self::Committed | Self::NeedsReview | Self::Uncertain | Self::Failed | Self::Aborted
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActionRecord {
    pub action_id: String,
    pub status: ActionStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason_code: Option<ReasonCode>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub gate_trace: Vec<GateDecision>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bound_target: Option<Target>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dispatched_at: Option<MonoMs>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effect_evidence: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub payload_hash: Option<String>,
    #[serde(default)]
    pub attempts: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub undo_kind: Option<String>,
    /// 已被哪个撤销动作还原。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub undone_by: Option<String>,
}

// ───────────────────────────── 任务报告 ─────────────────────────────

/// 报告中单条待复核或失败项：带原因与证据。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReportItem {
    pub action_id: String,
    pub reason_code: ReasonCode,
    pub detail: String,
}

/// 任务报告：固定栏目，未完成不包装成完成。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskReport {
    pub task_id: TaskId,
    pub verified: Vec<String>,
    pub needs_review: Vec<ReportItem>,
    pub failed_or_unexecuted: Vec<ReportItem>,
    pub irreversible: Vec<String>,
    /// 仍可撤销的已完成动作，按派发先后。
    #[serde(default)]
    pub undoable: Vec<String>,
}
