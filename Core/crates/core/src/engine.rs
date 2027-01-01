//! 核心状态机。所有状态变更都经 `Core::apply`，账本事件与命令由调用方拉取。

mod claim;
mod scene;

use fuyaprotocol::{ControlPermit, SceneAnchor, SceneBinding};
use std::collections::{BTreeMap, BTreeSet};

use fuyaprotocol::{
    ActionIntent, ActionRecord, ActionStatus, AskKind, CancelScope, CoreCommand, CoreEvent,
    EffectKind, EffectSignal, GateDecision, GateOutcome, InputSource, InstrRev, MonoMs,
    Observation, PlatformReceipt, ReasonCode, ReceiptStatus, ReportItem, Resolution, RiskClass,
    Scope, TaskId, TaskReport, ViewKind,
};

use crate::gate::{self, default_freshness_ms};
use crate::verify::{self, Verdict};

/// 自动重试上限（仅幂等动词）。
pub const MAX_RETRIES: u8 = 2;
/// 派发后等待效果核验的超时（毫秒）。
pub const VERIFY_TIMEOUT_MS: MonoMs = 2_000;
/// 快照格式版本。
pub const SNAPSHOT_SCHEMA: u32 = 1;

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
struct Pending {
    intent: ActionIntent,
    record: ActionRecord,
    #[serde(default)]
    corr_id: Option<u64>,
    #[serde(default)]
    confirm_hash: Option<String>,
    #[serde(default)]
    confirmed: bool,
    #[serde(default)]
    cancelled_after_dispatch: bool,
    #[serde(default)]
    timer_id: Option<u64>,
    /// 当前 corr_id 是否已收到回执；重复回执按迟到丢弃。
    #[serde(default)]
    receipted: bool,
    /// v1 自动核验只接受原窗口的后续观察。强绑定走带身份的专用回读。
    #[serde(skip)]
    origin: Option<(String, String)>,
    #[serde(skip)]
    binding: Option<Box<SceneBinding>>,
    #[serde(skip)]
    permit: Option<Box<ControlPermit>>,
    #[serde(skip)]
    claimed_at: Option<MonoMs>,
    #[serde(skip)]
    accepted_at: Option<MonoMs>,
}

#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
struct TaskState {
    task_id: Option<TaskId>,
    instr_rev: InstrRev,
    /// Zero selects legacy delivery. A control task never emits a bare dispatch.
    #[serde(default)]
    epoch: u64,
    #[serde(default)]
    last_frame: u64,
    cancelled: bool,
    #[serde(skip)]
    latest_obs: Option<Observation>,
    #[serde(default)]
    revoked: BTreeSet<String>,
    actions: BTreeMap<String, Pending>,
    next_corr: u64,
    next_timer: u64,
    late_events_dropped: u64,
    closed: bool,
    /// 提供方已申报这一版指令不再有新动作。
    #[serde(default)]
    claimed_rev: Option<InstrRev>,
}

impl TaskState {
    fn detach_host(&mut self) {
        self.latest_obs = None;
        for p in self.actions.values_mut() {
            match p.record.status {
                ActionStatus::Ready | ActionStatus::Dispatched => {
                    p.record.status = ActionStatus::Uncertain;
                    p.record.reason_code = Some(ReasonCode::ResultUncertain);
                    p.record.effect_evidence = Some("recovered_after_crash".into());
                }
                ActionStatus::Proposed | ActionStatus::Approved => {
                    p.record.status = ActionStatus::Aborted;
                    p.record.reason_code = Some(ReasonCode::ConfirmationExpired);
                }
                _ => {}
            }
            p.confirmed = false;
            p.confirm_hash = None;
            p.corr_id = None;
            p.timer_id = None;
            p.origin = None;
            if self.epoch != 0 {
                // Live platform handles and before-images do not survive a restart.
                p.record.undo_kind = None;
            }
            p.binding = None;
            p.permit = None;
            p.claimed_at = None;
            p.accepted_at = None;
        }
    }
}

/// 确定性核心。单写者，事件全序入账。
#[derive(Debug, Clone)]
pub struct Core {
    state: TaskState,
    outbox: Vec<CoreCommand>,
    ledger: Vec<CoreEvent>,
    freshness_ms: u64,
}

impl Default for Core {
    fn default() -> Self {
        Self::new()
    }
}

impl Core {
    pub fn new() -> Self {
        Self {
            state: TaskState::default(),
            outbox: Vec::new(),
            ledger: Vec::new(),
            freshness_ms: default_freshness_ms(),
        }
    }

    pub fn with_freshness(ms: u64) -> Self {
        let mut core = Self::new();
        core.freshness_ms = ms;
        core
    }

    pub fn instr_rev(&self) -> InstrRev {
        self.state.instr_rev
    }

    pub fn is_cancelled(&self) -> bool {
        self.state.cancelled
    }

    pub fn late_events_dropped(&self) -> u64 {
        self.state.late_events_dropped
    }

    pub fn corr_id(&self, action_id: &str) -> Option<u64> {
        self.state.actions.get(action_id).and_then(|p| p.corr_id)
    }

    pub fn action(&self, action_id: &str) -> Option<&ActionRecord> {
        self.state.actions.get(action_id).map(|p| &p.record)
    }

    pub fn ledger(&self) -> &[CoreEvent] {
        &self.ledger
    }

    /// 拉取自上次拉取以来的全部命令。
    pub fn poll_commands(&mut self) -> Vec<CoreCommand> {
        std::mem::take(&mut self.outbox)
    }

    /// 查看当前待交付命令的副本，不出队（FFI 缓冲区协商用）。
    pub fn peek_commands(&self) -> Vec<CoreCommand> {
        self.outbox.clone()
    }

    /// 把尚未交付的命令放回缓冲前端（FFI 宿主用；保持顺序）。
    pub fn requeue(&mut self, mut cmds: Vec<CoreCommand>) {
        cmds.append(&mut self.outbox);
        self.outbox = cmds;
    }

    /// 还原快照后的命令缓冲应为空，避免重放旧命令。
    pub fn restore(bytes: &[u8]) -> Result<Self, String> {
        #[derive(serde::Deserialize)]
        struct Snapshot {
            schema: u32,
            state: TaskState,
        }
        let snap: Snapshot = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
        if snap.schema != SNAPSHOT_SCHEMA {
            return Err(format!("unsupported snapshot schema {}", snap.schema));
        }
        let mut state = snap.state;
        state.detach_host();
        Ok(Self {
            state,
            outbox: Vec::new(),
            ledger: Vec::new(),
            freshness_ms: default_freshness_ms(),
        })
    }

    pub fn snapshot(&self) -> Result<Vec<u8>, String> {
        #[derive(serde::Serialize)]
        struct Snapshot<'a> {
            schema: u32,
            state: &'a TaskState,
        }
        // 不跨宿主保存活的观察、授权和定时器。旧版本写出的快照在 restore 处同样降级。
        let mut state = self.state.clone();
        state.detach_host();
        serde_json::to_vec(&Snapshot {
            schema: SNAPSHOT_SCHEMA,
            state: &state,
        })
        .map_err(|e| e.to_string())
    }

    /// 提交一个事件，返回由它直接引发的命令。
    pub fn apply(&mut self, event: CoreEvent) -> Result<Vec<CoreCommand>, String> {
        self.ledger.push(event.clone());
        match event {
            CoreEvent::StartTask { task_id, ts } => {
                if self.state.epoch > 0 {
                    return Err("cannot downgrade a control handle".into());
                }
                self.on_start(task_id, ts)
            }
            CoreEvent::StartControl {
                task_id,
                version,
                ts,
            } => self.on_start_control(task_id, version, ts),
            CoreEvent::ClaimControl {
                task_id,
                permit,
                payload,
                ts,
            } => self.claim_control(&task_id, &permit, &payload, ts),
            CoreEvent::SceneProposal {
                task_id,
                intent,
                observation,
                binding,
                ts,
            } => self.on_scene_proposal(&task_id, *intent, *observation, binding, ts),
            CoreEvent::SceneEffect {
                task_id,
                corr_id,
                instr_rev,
                anchor,
                signal,
            } => self.on_scene_effect(&task_id, corr_id, instr_rev, &anchor, *signal),
            CoreEvent::UserInput { task_id, input } => {
                self.on_user_input(&task_id, input.text, input.source)
            }
            CoreEvent::Cancel { task_id, ts } => self.on_cancel(&task_id, ts),
            CoreEvent::Observation {
                task_id,
                observation,
            } => self.on_observation(&task_id, observation),
            CoreEvent::Proposal {
                task_id,
                intent,
                ts,
            } => self.on_proposal(&task_id, intent, ts, None),
            CoreEvent::ConfirmReply {
                task_id,
                action_id,
                confirm_hash,
                approved,
                ts,
            } => self.on_confirm(&task_id, &action_id, &confirm_hash, approved, ts, None),
            CoreEvent::ConfirmScene {
                task_id,
                action_id,
                confirm_hash,
                live,
                observation,
                ts,
            } => self.on_confirm(
                &task_id,
                &action_id,
                &confirm_hash,
                true,
                ts,
                Some((live, observation)),
            ),
            CoreEvent::PlatformReceipt { task_id, receipt } => self.on_receipt(&task_id, receipt),
            CoreEvent::EffectSignal { task_id, signal } => self.on_effect(&task_id, signal, false),
            CoreEvent::PermissionChange { task_id, change } => {
                self.guard_task(&task_id)?;
                if change.granted {
                    self.state.revoked.remove(&change.capability);
                    Ok(())
                } else {
                    self.state.revoked.insert(change.capability);
                    self.state.latest_obs = None;
                    self.on_cancel(&task_id, change.ts)
                }
            }
            CoreEvent::Claim {
                task_id,
                instr_rev,
                ts,
            } => self.on_claim(&task_id, instr_rev, ts),
            CoreEvent::TimerFired { task_id, timer } => {
                self.on_timer(&task_id, timer.timer_id, timer.ts)
            }
        }
        .map(|()| self.poll_commands())
    }

    fn guard_task(&mut self, task_id: &str) -> Result<(), String> {
        match self.state.task_id.as_deref() {
            Some(t) if t == task_id => Ok(()),
            Some(other) => {
                self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
                Err(format!(
                    "event for task {task_id} but active task is {other}"
                ))
            }
            None => Err("no active task".into()),
        }
    }

    fn on_start_control(
        &mut self,
        task_id: TaskId,
        version: u32,
        ts: MonoMs,
    ) -> Result<(), String> {
        if version != 3 || task_id.is_empty() || self.state.task_id.as_deref() == Some(&task_id) {
            return Err("unsupported or reused control session".into());
        }
        let epoch = self
            .state
            .epoch
            .checked_add(1)
            .ok_or("control epoch exhausted")?;
        let revoked = std::mem::take(&mut self.state.revoked);
        self.on_start(task_id, ts)?;
        self.state.epoch = epoch;
        self.state.revoked = revoked;
        Ok(())
    }

    fn on_start(&mut self, task_id: TaskId, ts: MonoMs) -> Result<(), String> {
        self.outbox.clear();
        self.state = TaskState {
            task_id: Some(task_id.clone()),
            instr_rev: 0,
            ..TaskState::default()
        };
        self.emit(CoreCommand::EmitUI {
            view: ViewKind::Progress,
            payload: serde_json::json!({"phase": "warm", "taskId": task_id, "ts": ts}),
        });
        Ok(())
    }

    fn on_user_input(
        &mut self,
        task_id: &str,
        text: Option<String>,
        source: InputSource,
    ) -> Result<(), String> {
        self.guard_task(task_id)?;
        if self.state.epoch != 0 {
            self.state.epoch = self.state.epoch.saturating_add(1);
        }
        self.state.instr_rev = self.state.instr_rev.saturating_add(1);
        // 新指令延续墓碑之上的版本：取消标记只约束旧版本意图，由 instr_rev 栅栏统一表达。
        self.state.cancelled = false;
        self.state.closed = false;
        self.state.claimed_rev = None;
        self.retract_queued(ReasonCode::StaleInstruction);
        self.invalidate_stale();
        self.emit(CoreCommand::EmitUI {
            view: ViewKind::Transcript,
            payload: serde_json::json!({
                "instrRev": self.state.instr_rev,
                "text": text,
                "source": source,
                "final": true,
            }),
        });
        Ok(())
    }

    /// FFI 的 submit 与 poll 可以分开。还在邮箱里的命令可精确撤回；
    /// 已交给宿主的只能等回执，不能伪称从未发生。
    fn retract_queued(&mut self, reason: ReasonCode) -> u32 {
        let mut dropped = Vec::new();
        let mut timers = BTreeSet::new();
        self.outbox.retain(|cmd| {
            let inner = match cmd {
                CoreCommand::ControlDispatch { dispatch, .. } => dispatch.as_ref(),
                _ => cmd,
            };
            match inner {
                CoreCommand::Dispatch {
                    action_id, corr_id, ..
                } => {
                    if let Some(p) = self.state.actions.get_mut(action_id)
                        && p.corr_id == Some(*corr_id)
                        && p.record.status == ActionStatus::Dispatched
                        && !p.receipted
                    {
                        if reason == ReasonCode::StaleObservation && !scene::required(&p.intent) {
                            return true;
                        }
                        p.record.status = ActionStatus::Aborted;
                        p.record.reason_code = Some(reason);
                        dropped.push(action_id.clone());
                        p.record.dispatched_at = None;
                        p.corr_id = None;
                        timers.extend(p.timer_id.take());
                    }
                    false
                }
                CoreCommand::AskUser {
                    kind: AskKind::Confirm,
                    ..
                } => reason == ReasonCode::StaleObservation,
                CoreCommand::ScheduleTimer { timer_id, .. } => !timers.contains(timer_id),
                _ => true,
            }
        });
        let count = u32::try_from(dropped.len()).unwrap_or(u32::MAX);
        for id in dropped {
            self.emit_settled(&id);
        }
        count
    }

    fn on_cancel(&mut self, task_id: &str, ts: MonoMs) -> Result<(), String> {
        self.guard_task(task_id)?;
        if self.state.epoch != 0 {
            self.state.epoch = self.state.epoch.saturating_add(1);
        }
        self.state.instr_rev = self.state.instr_rev.saturating_add(1);
        self.state.cancelled = true;
        let mut undelivered = self.retract_queued(ReasonCode::Cancelled);
        let mut cancelled_ids = Vec::new();
        for (id, p) in self.state.actions.iter_mut() {
            match p.record.status {
                _ if p.unclaimed()
                    || matches!(
                        p.record.status,
                        ActionStatus::Proposed | ActionStatus::Ready | ActionStatus::Approved
                    ) =>
                {
                    p.record.status = ActionStatus::Aborted;
                    p.record.reason_code = Some(ReasonCode::Cancelled);
                    cancelled_ids.push(id.clone());
                    undelivered = undelivered.saturating_add(1);
                }
                ActionStatus::Dispatched => {
                    // 已送出的动作仍要回读。若界面完全不变，原来的时限就是唯一的收尾信号。
                    p.cancelled_after_dispatch = true;
                }
                _ => {}
            }
        }
        self.emit(CoreCommand::Cancel {
            scope: CancelScope::All,
            reason: "user_cancel".into(),
        });
        self.emit(CoreCommand::EmitUI {
            view: ViewKind::Progress,
            payload: serde_json::json!({
                "phase": "cancelled",
                "instrRev": self.state.instr_rev,
                "abortedUndelivered": undelivered,
                "ts": ts,
            }),
        });
        for id in cancelled_ids {
            self.emit_settled(&id);
        }
        self.maybe_finish(ts);
        Ok(())
    }

    /// 「我做完了」只是申报。旧版本的申报直接丢弃；当前版本的申报要等全部动作落定。
    fn on_claim(&mut self, task_id: &str, rev: InstrRev, ts: MonoMs) -> Result<(), String> {
        self.guard_task(task_id)?;
        if rev != self.state.instr_rev {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        }
        self.state.claimed_rev = Some(rev);
        // 改绑使用新动作 ID。申报收尾后，没有等候用户答复的旧提案不再阻塞报告。
        let mut dropped = Vec::new();
        for (id, p) in &mut self.state.actions {
            if p.record.status == ActionStatus::Proposed {
                p.record.status = ActionStatus::Aborted;
                dropped.push(id.clone());
            }
        }
        for id in dropped {
            self.emit_settled(&id);
        }
        self.maybe_finish(ts);
        Ok(())
    }

    /// 旧版本的未投递意图立即作废；已投递动作单独核实。
    fn invalidate_stale(&mut self) {
        let rev = self.state.instr_rev;
        let mut dropped = Vec::new();
        for (id, p) in &mut self.state.actions {
            if p.intent.instr_rev < rev
                && (p.unclaimed()
                    || matches!(
                        p.record.status,
                        ActionStatus::Proposed | ActionStatus::Ready | ActionStatus::Approved
                    ))
            {
                p.record.status = ActionStatus::Aborted;
                p.record.reason_code = Some(ReasonCode::StaleInstruction);
                p.confirmed = false;
                dropped.push(id.clone());
            }
        }
        for id in dropped {
            self.emit_settled(&id);
        }
    }

    fn on_observation(&mut self, task_id: &str, obs: Observation) -> Result<(), String> {
        self.guard_task(task_id)?;
        if let Some(prev) = &self.state.latest_obs
            && obs.seq <= prev.seq
        {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        }
        self.retract_queued(ReasonCode::StaleObservation);
        self.state.latest_obs = Some(obs.clone());
        // 挂起的核验：派发后收到新观察时求值。
        let awaiting: Vec<String> = self
            .state
            .actions
            .iter()
            .filter(|(_, p)| {
                p.record.status == ActionStatus::Dispatched
                    && p.receipted
                    && p.binding.is_none()
                    && p.record
                        .dispatched_at
                        .is_some_and(|at| obs.captured_at >= at)
                    && p.origin
                        .as_ref()
                        .is_none_or(|(app, window)| app == &obs.app_id && window == &obs.window_id)
            })
            .map(|(id, _)| id.clone())
            .collect();
        let now = obs.captured_at;
        for id in awaiting {
            let Some(p) = self.state.actions.get(&id) else {
                continue;
            };
            let expected = p.intent.expected_effect.clone();
            let verdict = verify::evaluate(&expected, &obs);
            self.settle(&id, verdict, Some(&obs), now);
        }
        self.maybe_finish(now);
        Ok(())
    }

    fn on_proposal(
        &mut self,
        task_id: &str,
        intent: ActionIntent,
        ts: Option<MonoMs>,
        binding: Option<Box<SceneBinding>>,
    ) -> Result<(), String> {
        self.guard_task(task_id)?;
        if intent.task_id != task_id {
            return Err("intent.task_id does not match active task".into());
        }
        if self.state.actions.contains_key(&intent.id) {
            return Ok(());
        }
        let now = ts.unwrap_or_else(|| self.state.latest_obs.as_ref().map_or(0, |o| o.captured_at));
        let risk = gate::classify(&intent);
        let mut record = ActionRecord {
            action_id: intent.id.clone(),
            status: ActionStatus::Proposed,
            reason_code: None,
            gate_trace: Vec::new(),
            bound_target: None,
            dispatched_at: None,
            effect_evidence: None,
            payload_hash: Some(intent.payload_hash()),
            attempts: 0,
            undo_kind: None,
            undone_by: None,
        };
        let decision = self.gate(&intent, risk, now, binding.as_deref());
        record.gate_trace.push(decision.clone());
        record.reason_code = Some(decision.reason_code);
        self.emit_decision(&decision);
        match decision.outcome {
            GateOutcome::Deny => record.status = ActionStatus::Aborted,
            GateOutcome::Confirm => {
                record.status = ActionStatus::Approved;
                self.emit(CoreCommand::AskUser {
                    kind: AskKind::Confirm,
                    payload: serde_json::json!({
                        "actionId": intent.id, "verb": intent.verb, "target": intent.target,
                        "params": intent.params, "expectedEffect": intent.expected_effect,
                        "riskClass": decision.risk_class, "confirmHash": decision.confirm_hash,
                        "reasons": decision.reasons,
                    }),
                });
            }
            GateOutcome::Allow => record.status = ActionStatus::Ready,
            GateOutcome::Rebind => {
                self.emit(CoreCommand::RequestObservation {
                    scope: Scope::Full,
                    priority: 0,
                    reason: "rebind".into(),
                });
            }
        }
        let id = intent.id.clone();
        self.state.actions.insert(
            id.clone(),
            Pending {
                intent,
                record,
                corr_id: None,
                confirm_hash: decision.confirm_hash,
                confirmed: false,
                cancelled_after_dispatch: false,
                timer_id: None,
                receipted: false,
                origin: None,
                binding,
                permit: None,
                claimed_at: None,
                accepted_at: None,
            },
        );
        if decision.outcome == GateOutcome::Allow {
            self.dispatch(&id, now);
        }
        Ok(())
    }

    /// 统一闸门：能力 → 版本 → 绑定 → 风险与授权。不静默：每种拒绝都带原因与解决路径。
    fn gate(
        &self,
        intent: &ActionIntent,
        risk: RiskClass,
        now: MonoMs,
        binding: Option<&SceneBinding>,
    ) -> GateDecision {
        let mk = |outcome, code, reason: &str, resolutions| {
            decision(intent, risk, outcome, code, reason, resolutions, None)
        };

        if self.state.cancelled {
            return mk(
                GateOutcome::Deny,
                ReasonCode::Cancelled,
                "任务已被用户叫停，不再派发新动作",
                vec![Resolution::PickOtherTarget],
            );
        }
        if !self.state.revoked.is_empty() {
            return mk(
                GateOutcome::Deny,
                ReasonCode::PermissionDenied,
                "所需权限已撤回，请先检查权限",
                vec![Resolution::OpenPermission],
            );
        }
        if let Some(reason) = gate::unsupported(intent) {
            return mk(
                GateOutcome::Deny,
                ReasonCode::UnsupportedCapability,
                reason,
                vec![Resolution::Escalate, Resolution::PickOtherTarget],
            );
        }
        if intent.instr_rev != self.state.instr_rev || intent.basis.instr_rev != intent.instr_rev {
            return mk(
                GateOutcome::Deny,
                ReasonCode::StaleInstruction,
                "意图基于旧版本指令，已作废",
                vec![Resolution::Reobserve],
            );
        }
        let Some(obs) = &self.state.latest_obs else {
            return mk(
                GateOutcome::Rebind,
                ReasonCode::StaleObservation,
                "还没有可用的观察，无法绑定目标",
                vec![Resolution::Reobserve],
            );
        };
        if (self.state.epoch > 0
            && (intent.instr_rev == 0 || (scene::required(intent) && binding.is_none())))
            || binding.is_some_and(|b| !scene::can_bind(intent, b, obs, now, self.freshness_ms))
        {
            return mk(
                GateOutcome::Deny,
                ReasonCode::StaleObservation,
                "缺少匹配的本机对象与新鲜观察",
                vec![Resolution::Reobserve],
            );
        }
        if intent.basis.obs_seq > obs.seq {
            return mk(
                GateOutcome::Rebind,
                ReasonCode::StaleObservation,
                "意图引用的观察尚不存在",
                vec![Resolution::Reobserve],
            );
        }
        if let Some(d) = check_target(intent, risk, obs, self.freshness_ms, now) {
            return d;
        }
        if intent.verb == "undo"
            && let Some(d) = self.check_undo(intent, risk, binding)
        {
            return d;
        }
        // A batch workbook edit remains reversible. Review still binds the
        // selected inputs and proposed copy, even on the offline path.
        let review_sheet =
            intent.verb == "save" && intent.params.get("review").is_some_and(|s| s == "sheet");
        if review_sheet || gate::needs_confirmation(risk) {
            return decision(
                intent,
                risk,
                GateOutcome::Confirm,
                ReasonCode::ConfirmationRequired,
                if review_sheet {
                    "核对要填写的单元格，确认后另存一份副本"
                } else {
                    "该动作会外发或删除内容，需你确认对象、范围与后果"
                },
                vec![Resolution::Confirm],
                Some(intent.payload_hash()),
            );
        }
        decision(
            intent,
            risk,
            GateOutcome::Allow,
            ReasonCode::Allowed,
            "允许执行",
            vec![],
            None,
        )
    }

    /// 撤销也是动作：只能撤销已核验、平台给出撤销方式、且尚未撤销过的那一步。
    fn check_undo(
        &self,
        intent: &ActionIntent,
        risk: RiskClass,
        binding: Option<&SceneBinding>,
    ) -> Option<GateDecision> {
        let target = intent
            .params
            .get("actionId")
            .and_then(|id| self.state.actions.get(id));
        let deny = |code, reason| {
            Some(decision(
                intent,
                risk,
                GateOutcome::Deny,
                code,
                reason,
                vec![Resolution::PickOtherTarget],
                None,
            ))
        };
        let Some(p) = target else {
            return deny(ReasonCode::TargetNotFound, "账本里没有这一步，无法撤销");
        };
        if p.record.status != ActionStatus::Committed || p.record.undone_by.is_some() {
            return deny(ReasonCode::TargetNotFound, "这一步没有完成或已经撤销过");
        }
        if let Some(old) = &p.binding
            && binding
                .is_none_or(|b| b.source != old.source || !scene::same(&old.live, &b.live, false))
        {
            return deny(ReasonCode::TargetMoved, "无法核对原来的对象，不能撤销");
        }
        if p.record.undo_kind.is_none() {
            return deny(ReasonCode::UnsupportedCapability, "这一步无法撤销");
        }
        None
    }

    fn recheck(&self, p: &Pending, now: MonoMs) -> Option<GateDecision> {
        (p.confirmed || p.record.attempts > 0).then(|| {
            self.gate(
                &p.intent,
                gate::classify(&p.intent),
                now,
                p.binding.as_deref(),
            )
        })
    }

    fn dispatch(&mut self, action_id: &str, now: MonoMs) {
        if self.state.cancelled {
            return;
        }
        let Some(p) = self.state.actions.get(action_id) else {
            return;
        };
        if p.record.status != ActionStatus::Ready {
            return;
        }
        // 确认与重试可能跨过换窗、改口、新观察和过期边界。
        let check = self.recheck(p, now);
        let Some(p) = self.state.actions.get_mut(action_id) else {
            return;
        };
        if let Some(d) = check
            && !(d.outcome == GateOutcome::Allow
                || (d.outcome == GateOutcome::Confirm
                    && p.confirmed
                    && d.confirm_hash == p.confirm_hash))
        {
            p.record.status = ActionStatus::Aborted;
            p.record.reason_code = Some(d.reason_code);
            p.record.gate_trace.push(d.clone());
            self.emit_decision(&d);
            return;
        }
        if p.intent.instr_rev != self.state.instr_rev
            || p.intent.basis.instr_rev != p.intent.instr_rev
        {
            p.record.status = ActionStatus::Aborted;
            p.record.reason_code = Some(ReasonCode::StaleInstruction);
            return;
        }
        if desktop_target(&p.intent) || p.binding.is_some() {
            p.origin = self
                .state
                .latest_obs
                .as_ref()
                .filter(|o| !o.window_id.is_empty())
                .map(|o| (o.app_id.clone(), o.window_id.clone()));
        }
        let corr = self.state.next_corr.wrapping_add(1);
        self.state.next_corr = corr;
        let timer_id = self.state.next_timer.wrapping_add(1);
        self.state.next_timer = timer_id;
        p.corr_id = Some(corr);
        p.receipted = false;
        p.timer_id = Some(timer_id);
        p.record.status = ActionStatus::Dispatched;
        p.record.dispatched_at = Some(now);
        p.record.reason_code = None;
        let intent = p.intent.clone();
        let timeout = gate::verify_timeout_ms(&intent.verb)
            .saturating_add(gate::hold_ms(&intent).unwrap_or(0));
        let dispatch = p.command(corr);
        p.claimed_at = None;
        if self.state.epoch > 0 {
            let permit = Box::new(ControlPermit {
                task_id: intent.task_id.clone(),
                instr_rev: intent.instr_rev,
                epoch: self.state.epoch,
                action_id: action_id.to_owned(),
                corr_id: corr,
                payload_hash: intent.payload_hash(),
                issued_at: now,
                expires_at: now.saturating_add(timeout),
                anchor: p.binding.as_ref().map(|b| b.live.clone()),
            });
            p.permit = Some(permit.clone());
            p.accepted_at = None;
            self.emit(CoreCommand::ControlDispatch {
                permit,
                dispatch: Box::new(dispatch),
            });
        } else {
            self.emit(dispatch);
        }
        self.emit(CoreCommand::ScheduleTimer {
            timer_id,
            fire_at: now.saturating_add(timeout),
            purpose: "verify_timeout".into(),
        });
    }

    fn on_confirm(
        &mut self,
        task_id: &str,
        action_id: &str,
        confirm_hash: &str,
        approved: bool,
        ts: MonoMs,
        refresh: Option<(Box<SceneAnchor>, Box<Observation>)>,
    ) -> Result<(), String> {
        self.guard_task(task_id)?;
        let Some(p) = self.state.actions.get_mut(action_id) else {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        };
        if p.record.status != ActionStatus::Approved {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        }
        if self.state.cancelled || p.intent.instr_rev != self.state.instr_rev {
            p.record.status = ActionStatus::Aborted;
            p.record.reason_code = Some(if self.state.cancelled {
                ReasonCode::Cancelled
            } else {
                ReasonCode::StaleInstruction
            });
            return Ok(());
        }
        if p.confirm_hash.as_deref() != Some(confirm_hash) {
            self.emit(CoreCommand::AskUser {
                kind: AskKind::Confirm,
                payload: serde_json::json!({
                    "actionId": action_id,
                    "outcome": "payload_changed",
                    "reason": "确认与当前载荷不匹配，已失效，请重新确认",
                }),
            });
            return Ok(());
        }
        if !approved {
            p.record.status = ActionStatus::Aborted;
            p.record.reason_code = Some(ReasonCode::PolicyDenied);
            self.emit_settled(action_id);
            self.maybe_finish(ts);
            return Ok(());
        }
        if p.intent.payload_hash() != confirm_hash {
            p.record.status = ActionStatus::Aborted;
            p.record.reason_code = Some(ReasonCode::PayloadChanged);
            return Ok(());
        }
        if !p.refresh_approval(
            refresh,
            &mut self.state.latest_obs,
            &mut self.state.last_frame,
            ts,
            self.freshness_ms,
        ) {
            p.record.status = ActionStatus::Aborted;
            p.record.reason_code = Some(ReasonCode::ConfirmationExpired);
            self.emit_settled(action_id);
            self.maybe_finish(ts);
            return Ok(());
        }
        p.confirmed = true;
        p.record.status = ActionStatus::Ready;
        self.dispatch(action_id, ts);
        if self
            .action(action_id)
            .is_some_and(|r| r.status.is_terminal())
        {
            self.emit_settled(action_id);
            self.maybe_finish(ts);
        }
        Ok(())
    }

    fn on_receipt(&mut self, task_id: &str, receipt: PlatformReceipt) -> Result<(), String> {
        self.guard_task(task_id)?;
        let Some(p) = self.state.actions.get_mut(&receipt.action_id) else {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        };
        if p.record.status != ActionStatus::Dispatched
            || p.receipted
            || p.corr_id != Some(receipt.corr_id)
            || p.permit.as_ref().is_some_and(|permit| {
                receipt.ts < permit.issued_at
                    || receipt.ts > permit.expires_at
                    || p.claimed_at.is_some_and(|claimed| receipt.ts < claimed)
                    || (p.claimed_at.is_none() && receipt.status != ReceiptStatus::Rejected)
            })
        {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        }
        p.receipted = true;
        p.record.undo_kind = receipt.undo_kind.clone();
        match receipt.status {
            ReceiptStatus::Accepted => p.accepted_at = Some(receipt.ts),
            ReceiptStatus::Rejected => {
                let retryable = !p.unclaimed()
                    && p.binding.is_none()
                    && gate::is_idempotent(&p.intent.verb)
                    && p.record.attempts < MAX_RETRIES
                    && !self.state.cancelled
                    && p.intent.instr_rev == self.state.instr_rev;
                if retryable {
                    p.record.attempts = p.record.attempts.saturating_add(1);
                    p.record.status = ActionStatus::Ready;
                    p.record.reason_code = None;
                    p.corr_id = None;
                    let id = receipt.action_id.clone();
                    self.dispatch(&id, receipt.ts);
                } else {
                    p.record.status = ActionStatus::Failed;
                    p.record.reason_code = Some(ReasonCode::VerificationFailed);
                    p.record.effect_evidence = receipt.detail.clone();
                }
            }
            ReceiptStatus::Uncertain => {
                // 结果未知：不自动重试，如实报告并交付核验入口。
                p.record.status = ActionStatus::Uncertain;
                p.record.reason_code = Some(ReasonCode::ResultUncertain);
                p.record.effect_evidence = receipt.detail.clone();
                let action_id = receipt.action_id.clone();
                self.emit(CoreCommand::AskUser {
                    kind: AskKind::Report,
                    payload: serde_json::json!({
                        "actionId": action_id,
                        "outcome": "uncertain",
                        "reason": "动作已交给系统但结果未知，不会自动重试，请复核",
                    }),
                });
            }
        }
        if self
            .action(&receipt.action_id)
            .is_some_and(|r| r.status.is_terminal())
        {
            self.emit_settled(&receipt.action_id);
        }
        self.maybe_finish(receipt.ts);
        Ok(())
    }

    fn on_effect(
        &mut self,
        task_id: &str,
        signal: EffectSignal,
        sampled: bool,
    ) -> Result<(), String> {
        self.guard_task(task_id)?;
        let Some(p) = self.state.actions.get(&signal.action_id) else {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        };
        if p.record.status != ActionStatus::Dispatched
            || !p.receipted
            || p.binding.is_some() != sampled
            || signal.observed.as_ref().is_some_and(|o| {
                o.seq <= p.intent.basis.obs_seq
                    || o.captured_at > signal.ts
                    || p.record.dispatched_at.is_none_or(|at| o.captured_at < at)
                    || p.origin
                        .as_ref()
                        .is_some_and(|(app, window)| app != &o.app_id || window != &o.window_id)
            })
        {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        }
        let verdict = match signal.kind {
            EffectKind::Timeout => Verdict::Inconclusive,
            _ if signal.violated => Verdict::Violated,
            _ => match &signal.observed {
                Some(obs) => verify::evaluate(&p.intent.expected_effect, obs),
                None => Verdict::Inconclusive,
            },
        };
        if signal.kind == EffectKind::Timeout {
            let Some(p) = self.state.actions.get_mut(&signal.action_id) else {
                return Ok(());
            };
            if p.cancelled_after_dispatch {
                p.record.status = ActionStatus::NeedsReview;
                p.record.reason_code = Some(ReasonCode::Cancelled);
            } else {
                p.record.status = ActionStatus::NeedsReview;
                p.record.reason_code = Some(ReasonCode::VerificationTimeout);
            }
            p.record.effect_evidence = Some("timeout".into());
            p.timer_id = None;
            self.emit_settled(&signal.action_id);
        } else {
            self.settle(
                &signal.action_id,
                verdict,
                signal.observed.as_ref(),
                signal.ts,
            );
        }
        self.maybe_finish(signal.ts);
        Ok(())
    }

    fn settle(&mut self, action_id: &str, verdict: Verdict, obs: Option<&Observation>, ts: MonoMs) {
        let Some(p) = self.state.actions.get_mut(action_id) else {
            return;
        };
        if p.record.status != ActionStatus::Dispatched {
            return;
        }
        let evidence = obs.map(|o| format!("obs:{}", o.seq));
        let mut undone: Option<String> = None;
        match verdict {
            Verdict::Verified => {
                p.record.status = ActionStatus::Committed;
                p.record.reason_code = if p.cancelled_after_dispatch {
                    Some(ReasonCode::Cancelled)
                } else {
                    None
                };
                p.record.effect_evidence = evidence;
                if p.intent.verb == "undo" {
                    undone = p.intent.params.get("actionId").cloned();
                }
            }
            Verdict::Violated => {
                p.record.status = ActionStatus::Failed;
                p.record.reason_code = Some(ReasonCode::VerificationFailed);
                p.record.effect_evidence = evidence;
            }
            Verdict::Inconclusive => {
                p.record.status = ActionStatus::NeedsReview;
                p.record.reason_code = Some(if p.cancelled_after_dispatch {
                    ReasonCode::Cancelled
                } else {
                    ReasonCode::ResultUncertain
                });
                p.record.effect_evidence = evidence;
            }
        }
        if p.record.status != ActionStatus::Dispatched {
            p.timer_id = None;
        }
        let _ = ts;
        self.emit_settled(action_id);
        if let Some(id) = undone {
            if let Some(original) = self.state.actions.get_mut(&id) {
                original.record.undone_by = Some(action_id.to_owned());
            }
            self.emit_settled(&id);
        }
    }

    fn on_timer(&mut self, task_id: &str, timer_id: u64, ts: MonoMs) -> Result<(), String> {
        self.guard_task(task_id)?;
        let target: Option<String> = self
            .state
            .actions
            .iter()
            .find(|(_, p)| {
                p.timer_id == Some(timer_id) && p.record.status == ActionStatus::Dispatched
            })
            .map(|(id, _)| id.clone());
        if let Some(id) = target
            && let Some(p) = self.state.actions.get_mut(&id)
        {
            if let Some(expiry) = p.permit.as_ref().map(|permit| permit.expires_at)
                && ts < expiry
            {
                self.emit(CoreCommand::ScheduleTimer {
                    timer_id,
                    fire_at: expiry,
                    purpose: "verify_timeout".into(),
                });
                return Ok(());
            }
            p.record.status = if p.unclaimed() {
                ActionStatus::Aborted
            } else {
                ActionStatus::NeedsReview
            };
            p.record.reason_code = Some(if p.cancelled_after_dispatch {
                ReasonCode::Cancelled
            } else {
                ReasonCode::VerificationTimeout
            });
            p.record.effect_evidence = Some("timeout".into());
            p.timer_id = None;
            self.emit_settled(&id);
        }
        self.maybe_finish(ts);
        Ok(())
    }

    fn maybe_finish(&mut self, ts: MonoMs) {
        if self.state.closed || self.state.task_id.is_none() {
            return;
        }
        let any_open = self.state.actions.values().any(|p| {
            matches!(
                p.record.status,
                ActionStatus::Proposed
                    | ActionStatus::Ready
                    | ActionStatus::Approved
                    | ActionStatus::Dispatched
            )
        });
        let claimed = self.state.claimed_rev == Some(self.state.instr_rev);
        if any_open || !(self.state.cancelled || claimed) {
            return;
        }
        self.state.closed = true;
        let report = self.report();
        self.emit(CoreCommand::EmitUI {
            view: ViewKind::Report,
            payload: serde_json::to_value(&report).unwrap_or(serde_json::Value::Null),
        });
        let _ = ts;
    }

    /// 生成任务报告：固定三栏 + 不可撤回动作单列。只有 `committed` 进入已核验完成。
    pub fn report(&self) -> TaskReport {
        let mut verified = Vec::new();
        let mut needs_review = Vec::new();
        let mut failed_or_unexecuted = Vec::new();
        let mut irreversible = Vec::new();
        let mut undoable: Vec<(MonoMs, String)> = Vec::new();
        for p in self.state.actions.values() {
            let id = p.record.action_id.clone();
            let risk = gate::classify(&p.intent);
            match p.record.status {
                ActionStatus::Committed => {
                    verified.push(id.clone());
                    if p.record.undo_kind.is_some() && p.record.undone_by.is_none() {
                        undoable.push((p.record.dispatched_at.unwrap_or(0), id.clone()));
                    }
                    if risk == RiskClass::Irreversible {
                        irreversible.push(id);
                    }
                }
                ActionStatus::NeedsReview | ActionStatus::Uncertain => {
                    needs_review.push(ReportItem {
                        action_id: id,
                        reason_code: p.record.reason_code.unwrap_or(ReasonCode::ResultUncertain),
                        detail: p.record.effect_evidence.clone().unwrap_or_default(),
                    });
                }
                ActionStatus::Failed | ActionStatus::Aborted => {
                    failed_or_unexecuted.push(ReportItem {
                        action_id: id,
                        reason_code: p
                            .record
                            .reason_code
                            .unwrap_or(ReasonCode::VerificationFailed),
                        detail: String::new(),
                    });
                }
                _ => {}
            }
        }
        undoable.sort();
        TaskReport {
            task_id: self.state.task_id.clone().unwrap_or_default(),
            verified,
            needs_review,
            failed_or_unexecuted,
            irreversible,
            undoable: undoable.into_iter().map(|(_, id)| id).collect(),
        }
    }

    /// 动作落定（或作废）即告知界面；界面不必自己推断状态。
    fn emit_settled(&mut self, action_id: &str) {
        let Some(p) = self.state.actions.get(action_id) else {
            return;
        };
        let payload = serde_json::json!({
            "phase": "settled",
            "actionId": action_id,
            "status": p.record.status,
            "reasonCode": p.record.reason_code,
            "undoable": p.record.undo_kind.is_some() && p.record.undone_by.is_none(),
            "undoneBy": p.record.undone_by,
        });
        self.emit(CoreCommand::EmitUI {
            view: ViewKind::Progress,
            payload,
        });
    }

    fn emit_decision(&mut self, d: &GateDecision) {
        self.emit(CoreCommand::EmitUI {
            view: ViewKind::Preview,
            payload: serde_json::to_value(d).unwrap_or(serde_json::Value::Null),
        });
    }

    fn emit(&mut self, cmd: CoreCommand) {
        self.outbox.push(cmd);
    }
}

fn decision(
    intent: &ActionIntent,
    risk: RiskClass,
    outcome: GateOutcome,
    code: ReasonCode,
    reason: &str,
    resolutions: Vec<Resolution>,
    confirm_hash: Option<String>,
) -> GateDecision {
    GateDecision {
        action_id: intent.id.clone(),
        outcome,
        reason_code: code,
        reasons: vec![reason.to_owned()],
        resolutions,
        risk_class: risk,
        confirm_hash,
    }
}

/// 绑定校验：点目标查新鲜度窗口；语义元素查最新观察中的存在性、角色与可用性。
fn desktop_target(intent: &ActionIntent) -> bool {
    use fuyaprotocol::TargetKind::{Element, Point, Selection, Window};
    intent
        .target
        .as_ref()
        .is_some_and(|t| matches!(t.kind, Element | Point | Selection | Window))
}

fn check_target(
    intent: &ActionIntent,
    risk: RiskClass,
    obs: &Observation,
    freshness_ms: MonoMs,
    now: MonoMs,
) -> Option<GateDecision> {
    let target = intent.target.as_ref()?;
    let rebind = |code, reason: &str| {
        decision(
            intent,
            risk,
            GateOutcome::Rebind,
            code,
            reason,
            vec![Resolution::Reobserve],
            None,
        )
    };
    if desktop_target(intent) {
        if intent.basis.obs_seq != obs.seq || now < obs.captured_at {
            return Some(rebind(
                ReasonCode::StaleObservation,
                "提案与当前观察时序不一致，请重新观察",
            ));
        }
        if target.app_id.as_ref().is_some_and(|app| app != &obs.app_id) {
            return Some(rebind(
                ReasonCode::TargetMoved,
                "当前应用与目标不一致，请重新观察",
            ));
        }
    }
    match target.kind {
        fuyaprotocol::TargetKind::Point => (now.saturating_sub(obs.captured_at) > freshness_ms)
            .then(|| {
                rebind(
                    ReasonCode::StaleObservation,
                    "点目标的观察已过期，需重新观察后绑定",
                )
            }),
        fuyaprotocol::TargetKind::Element => {
            let Some(tree) = &obs.tree else {
                return Some(rebind(
                    ReasonCode::StaleObservation,
                    "最新观察不含语义树，需重新观察",
                ));
            };
            let Some(id) = target.r#ref.as_ref().filter(|id| !id.is_empty()) else {
                return Some(rebind(ReasonCode::TargetNotFound, "缺少控件的观察编号"));
            };
            let mut matches = tree.elements.iter().filter(|e| &e.id == id);
            let Some(el) = matches.next() else {
                return Some(
                    if tree.completeness == fuyaprotocol::Completeness::Complete {
                        decision(
                            intent,
                            risk,
                            GateOutcome::Deny,
                            ReasonCode::TargetNotFound,
                            "最新界面中找不到目标控件",
                            vec![Resolution::Reobserve, Resolution::PickOtherTarget],
                            None,
                        )
                    } else {
                        rebind(
                            ReasonCode::NotCoveredByObservation,
                            "当前观察未覆盖该控件，不能据此判断它存在",
                        )
                    },
                );
            };
            if matches.next().is_some() {
                return Some(rebind(
                    ReasonCode::TargetAmbiguous,
                    "同一个观察编号对应多个控件",
                ));
            }
            if target.role.as_ref().is_some_and(|role| role != &el.role)
                || target
                    .label
                    .as_ref()
                    .is_some_and(|label| label != &el.label)
            {
                return Some(rebind(
                    ReasonCode::TargetMoved,
                    "目标控件角色或名称发生变化，请重新观察",
                ));
            }
            if !el.enabled {
                return Some(decision(
                    intent,
                    risk,
                    GateOutcome::Deny,
                    ReasonCode::ElementDisabled,
                    "目标控件当前不可用",
                    vec![Resolution::PickOtherTarget, Resolution::Escalate],
                    None,
                ));
            }
            None
        }
        _ => None,
    }
}
