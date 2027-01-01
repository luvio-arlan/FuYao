//! T0 核心不变量与三条硬保证：零未核实完成、零叫停后派发、结果未知不重试、崩溃可恢复、确定性重放。

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
use std::collections::BTreeMap;

use fuyacore::{Core, MAX_RETRIES, VERIFY_TIMEOUT_MS};
use fuyaprotocol::{
    ActionIntent, ActionStatus, AskKind, Basis, CancelScope, Completeness, CoreCommand, CoreEvent,
    DispatchMode, EffectKind, EffectSignal, Element, GateOutcome, InputSource, MonoMs, Observation,
    PlatformReceipt, ReasonCode, ReceiptStatus, Rect, RiskClass, Scope, SemanticTree, Target,
    TargetKind, UserInput, ViewKind,
};

const T: &str = "task-1";

fn el(id: &str, role: &str, label: &str, value: Option<&str>, enabled: bool) -> Element {
    Element {
        id: id.into(),
        role: role.into(),
        subrole: None,
        label: label.into(),
        value: value.map(str::to_owned),
        enabled,
        actions: vec!["AXPress".into()],
        bounds: Rect {
            x: 0,
            y: 0,
            w: 10,
            h: 10,
        },
        parent: None,
        depth: 0,
    }
}

fn obs(seq: u64, at: MonoMs, focus_epoch: u64, elements: Vec<Element>) -> Observation {
    Observation {
        seq,
        captured_at: at,
        focus_epoch,
        app_id: "com.apple.Notes".into(),
        window_id: "w-1".into(),
        scope: Scope::Window,
        tree: Some(SemanticTree {
            elements,
            completeness: Completeness::Complete,
            covers: vec!["window:w-1".into()],
        }),
        frame_digest: None,
    }
}

fn base_obs(seq: u64, at: MonoMs) -> Observation {
    obs(
        seq,
        at,
        1,
        vec![
            el("e1", "AXButton", "备注", None, true),
            el("e2", "AXTextField", "标题", Some("旧"), true),
            el("e3", "AXButton", "发送", None, true),
            el("e4", "AXButton", "已禁用", None, false),
        ],
    )
}

fn intent(id: &str, rev: u64, verb: &str, obs_seq: u64, effect: &str) -> ActionIntent {
    ActionIntent {
        id: id.into(),
        task_id: T.into(),
        instr_rev: rev,
        verb: verb.into(),
        target: Some(Target {
            kind: TargetKind::Element,
            r#ref: Some("e2".into()),
            label: None,
            role: None,
            app_id: None,
            point: None,
        }),
        params: BTreeMap::new(),
        expected_effect: effect.into(),
        risk_hint: None,
        basis: Basis {
            obs_seq,
            instr_rev: rev,
        },
    }
}

fn start() -> Core {
    let mut c = Core::new();
    c.apply(CoreEvent::StartTask {
        task_id: T.into(),
        ts: 0,
    })
    .unwrap();
    c
}

fn input(c: &mut Core, text: &str, ts: MonoMs) -> Vec<CoreCommand> {
    c.apply(CoreEvent::UserInput {
        task_id: T.into(),
        input: UserInput {
            text: Some(text.into()),
            source: InputSource::Voice,
            ts,
        },
    })
    .unwrap()
}

fn observe(c: &mut Core, o: Observation) -> Vec<CoreCommand> {
    c.apply(CoreEvent::Observation {
        task_id: T.into(),
        observation: o,
    })
    .unwrap()
}

fn propose(c: &mut Core, i: ActionIntent) -> Vec<CoreCommand> {
    propose_at(c, i, None)
}

fn propose_at(c: &mut Core, i: ActionIntent, ts: Option<MonoMs>) -> Vec<CoreCommand> {
    c.apply(CoreEvent::Proposal {
        task_id: T.into(),
        intent: i,
        ts,
    })
    .unwrap()
}

fn cancel(c: &mut Core, ts: MonoMs) -> Vec<CoreCommand> {
    c.apply(CoreEvent::Cancel {
        task_id: T.into(),
        ts,
    })
    .unwrap()
}

fn receipt(c: &mut Core, corr: u64, id: &str, status: ReceiptStatus) -> Vec<CoreCommand> {
    c.apply(CoreEvent::PlatformReceipt {
        task_id: T.into(),
        receipt: PlatformReceipt {
            corr_id: corr,
            action_id: id.into(),
            status,
            detail: None,
            undo_kind: None,
            ts: 100,
        },
    })
    .unwrap()
}

fn signal(
    c: &mut Core,
    id: &str,
    kind: EffectKind,
    observed: Option<Observation>,
    violated: bool,
) -> Vec<CoreCommand> {
    c.apply(CoreEvent::EffectSignal {
        task_id: T.into(),
        signal: EffectSignal {
            action_id: id.into(),
            kind,
            observed,
            violated,
            ts: 100,
        },
    })
    .unwrap()
}

fn confirm(c: &mut Core, id: &str, hash: &str, approved: bool) -> Vec<CoreCommand> {
    c.apply(CoreEvent::ConfirmReply {
        task_id: T.into(),
        action_id: id.into(),
        confirm_hash: hash.into(),
        approved,
        ts: 100,
    })
    .unwrap()
}

fn dispatches(cmds: &[CoreCommand]) -> Vec<(String, u64)> {
    cmds.iter()
        .filter_map(|c| match c {
            CoreCommand::Dispatch {
                action_id, corr_id, ..
            } => Some((action_id.clone(), *corr_id)),
            _ => None,
        })
        .collect()
}

fn confirm_hash(cmds: &[CoreCommand]) -> String {
    cmds.iter()
        .find_map(|c| match c {
            CoreCommand::AskUser {
                kind: AskKind::Confirm,
                payload,
            } => payload
                .get("confirmHash")
                .and_then(|v| v.as_str())
                .map(str::to_owned),
            _ => None,
        })
        .expect("confirm request")
}

// ───────────── 硬保证 1：零未核实完成 ─────────────

#[test]
fn verified_effect_commits() {
    let mut c = start();
    input(&mut c, "把标题改成新", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    let d = dispatches(&cmds);
    assert_eq!(d.len(), 1);
    receipt(&mut c, d[0].1, "a1", ReceiptStatus::Accepted);
    // 模型不能自己宣称完成：没有新观察前状态仍是 dispatched，不进入 committed。
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);

    let mut after = base_obs(2, 30);
    after.tree.as_mut().unwrap().elements[1].value = Some("新".into());
    observe(&mut c, after);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Committed);
    assert_eq!(c.report().verified, vec!["a1"]);
}

#[test]
fn wrong_value_never_commits() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    // 观察显示值没变 → 核验失败，不是完成。
    observe(&mut c, base_obs(2, 30));
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Failed);
    assert_eq!(
        c.action("a1").unwrap().reason_code,
        Some(ReasonCode::VerificationFailed)
    );
    assert!(c.report().verified.is_empty());
    assert_eq!(c.report().failed_or_unexecuted.len(), 1);
}

#[test]
fn unknown_predicate_goes_to_needs_review_not_verified() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, "some_custom_predicate(1)"),
    );
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    observe(&mut c, base_obs(2, 30));
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::NeedsReview);
    assert!(!c.report().verified.contains(&"a1".to_string()));
    assert_eq!(c.report().needs_review.len(), 1);
}

#[test]
fn timeout_is_needs_review_never_success() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    let timer_id = cmds
        .iter()
        .find_map(|c| match c {
            CoreCommand::ScheduleTimer {
                timer_id, fire_at, ..
            } => Some((*timer_id, *fire_at)),
            _ => None,
        })
        .unwrap();
    assert_eq!(timer_id.1, 20 + VERIFY_TIMEOUT_MS);
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    c.apply(CoreEvent::TimerFired {
        task_id: T.into(),
        timer: fuyaprotocol::TimerFired {
            timer_id: timer_id.0,
            ts: timer_id.1,
        },
    })
    .unwrap();
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::NeedsReview);
    assert_eq!(
        c.action("a1").unwrap().reason_code,
        Some(ReasonCode::VerificationTimeout)
    );
    assert!(c.report().verified.is_empty());
    assert_eq!(c.report().needs_review[0].action_id, "a1");
}

#[test]
fn partial_observation_does_not_claim_absent_element() {
    let mut c = start();
    input(&mut c, "x", 10);
    let mut partial = obs(1, 20, 1, vec![el("e1", "AXButton", "备注", None, true)]);
    partial.tree.as_mut().unwrap().completeness = Completeness::Partial;
    partial.tree.as_mut().unwrap().covers = vec!["e1".into()];
    observe(&mut c, partial);
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    // 目标不在已覆盖范围 → 不发派，要求重新观察。
    assert!(dispatches(&cmds).is_empty());
    assert!(
        cmds.iter()
            .any(|c| matches!(c, CoreCommand::RequestObservation { .. }))
    );
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Proposed);
}

#[test]
fn partial_tree_verify_inconclusive() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    let mut partial = obs(2, 30, 1, vec![el("e1", "AXButton", "备注", None, true)]);
    partial.tree.as_mut().unwrap().completeness = Completeness::Partial;
    partial.tree.as_mut().unwrap().covers = vec!["e1".into()];
    observe(&mut c, partial);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::NeedsReview);
}

// ───────────── 硬保证 2：零叫停后派发 ─────────────

#[test]
fn cancel_stops_all_subsequent_dispatch() {
    let mut c = start();
    input(&mut c, "打开所有应用", 10);
    let cmds = cancel(&mut c, 20);
    assert!(cmds.iter().any(|c| matches!(
        c,
        CoreCommand::Cancel {
            scope: CancelScope::All,
            ..
        }
    )));

    // 叫停后任何新提案都不得派发，而且被拦必须带原因与解决路径。
    observe(&mut c, base_obs(1, 30));
    let cmds = propose(
        &mut c,
        intent(
            "a1",
            1,
            "open_app",
            1,
            r#"app_frontmost("com.apple.Notes")"#,
        ),
    );
    assert!(dispatches(&cmds).is_empty());
    let rec = c.action("a1").unwrap();
    assert_eq!(rec.status, ActionStatus::Aborted);
    assert_eq!(rec.reason_code, Some(ReasonCode::Cancelled));
    let gate = rec.gate_trace.last().unwrap();
    assert_eq!(gate.outcome, GateOutcome::Deny);
    assert!(!gate.reasons.is_empty());
    assert!(!gate.resolutions.is_empty());
}

#[test]
fn cancel_aborts_undelivered_and_flags_dispatched() {
    let mut c = start();
    input(&mut c, "做两件事", 10);
    observe(&mut c, base_obs(1, 15));
    // a1 已派发；a2 等待确认（未投递）。
    let cmds1 = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    assert_eq!(dispatches(&cmds1).len(), 1);
    receipt(
        &mut c,
        dispatches(&cmds1)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    let mut send = intent("a2", 1, "send", 1, r#"element_value("e2") == "已发送""#);
    send.target.as_mut().unwrap().r#ref = Some("e3".into());
    let cmds2 = propose(&mut c, send);
    assert!(dispatches(&cmds2).is_empty());
    assert_eq!(c.action("a2").unwrap().status, ActionStatus::Approved);

    let cmds = cancel(&mut c, 40);
    let all_cancelled = cmds.iter().any(|c| {
        matches!(
            c,
            CoreCommand::Cancel {
                scope: CancelScope::All,
                ..
            }
        )
    });
    assert!(all_cancelled);
    // 未投递的 a2 立即作废；已交给系统的 a1 不重试、按实际观察结算。
    assert_eq!(c.action("a2").unwrap().status, ActionStatus::Aborted);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);
    // 迟到的确认不得复活 a2：调用方不知其哈希，任何答复都只落在非 Approved 状态上。
    let cmds = confirm(&mut c, "a2", "0000000000000000", true);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(c.action("a2").unwrap().status, ActionStatus::Aborted);
    assert!(
        dispatches(&propose(
            &mut c,
            intent("a3", 1, "type", 1, r#"element_value("e2") == "x""#)
        ))
        .is_empty()
    );

    // a1 的真实效果：已生效 → committed（如实记录曾受叫停影响），且报告单列。
    let mut after = base_obs(2, 50);
    after.tree.as_mut().unwrap().elements[1].value = Some("新".into());
    observe(&mut c, after);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Committed);
    assert_eq!(
        c.action("a1").unwrap().reason_code,
        Some(ReasonCode::Cancelled)
    );
    let report = c.report();
    assert!(report.verified.contains(&"a1".to_string()));
    assert!(
        report
            .failed_or_unexecuted
            .iter()
            .any(|i| i.action_id == "a2" && i.reason_code == ReasonCode::Cancelled)
    );
}

#[test]
fn cancel_after_dispatch_unverified_ends_needs_review() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    receipt(&mut c, 1, "a1", ReceiptStatus::Accepted);
    cancel(&mut c, 30);
    // 观察显示没生效 → failed，不重试。
    observe(&mut c, base_obs(2, 40));
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Failed);
}

// ───────────── 版本栅栏与中途改口 ─────────────

#[test]
fn steering_invalidates_old_basis_and_keeps_verified() {
    let mut c = start();
    input(&mut c, "按单价排", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    let mut after = base_obs(2, 30);
    after.tree.as_mut().unwrap().elements[1].value = Some("新".into());
    observe(&mut c, after);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Committed);

    // 改口：版本加一；旧版本提案即使后来才到也只能被拒为 stale_instruction。
    let cmds = input(&mut c, "等等，按含税到手价", 40);
    assert!(cmds.iter().any(|c| matches!(
        c,
        CoreCommand::EmitUI {
            view: fuyaprotocol::ViewKind::Transcript,
            ..
        }
    )));
    let cmds = propose(
        &mut c,
        intent("a2", 1, "type", 2, r#"element_value("e2") == "x""#),
    );
    assert!(dispatches(&cmds).is_empty());
    let rec = c.action("a2").unwrap();
    assert_eq!(rec.status, ActionStatus::Aborted);
    assert_eq!(rec.reason_code, Some(ReasonCode::StaleInstruction));
    // 已核验的 a1 不受影响。
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Committed);

    // 新版本的提案正常派发。
    let cmds = propose(
        &mut c,
        intent("a3", 2, "type", 2, r#"element_value("e2") == "y""#),
    );
    assert_eq!(dispatches(&cmds).len(), 1);
}

#[test]
fn basis_rev_mismatch_is_stale() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let mut i = intent("a1", 1, "type", 1, r#"element_value("e2") == "x""#);
    i.basis.instr_rev = 0;
    let cmds = propose(&mut c, i);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(
        c.action("a1").unwrap().reason_code,
        Some(ReasonCode::StaleInstruction)
    );
}

// ───────────── 统一闸门：风险、确认、绑定、新鲜度 ─────────────

#[test]
fn risk_is_classified_by_core_not_by_hint() {
    let mut c = start();
    input(&mut c, "发出去", 10);
    observe(&mut c, base_obs(1, 20));
    let mut i = intent("a1", 1, "send", 1, r#"element_value("e2") == "已发""#);
    i.target.as_mut().unwrap().r#ref = Some("e3".into());
    i.risk_hint = Some(RiskClass::Navigate); // 模型想降级
    let cmds = propose(&mut c, i);
    assert!(dispatches(&cmds).is_empty());
    let gate = c.action("a1").unwrap().gate_trace.last().unwrap().clone();
    assert_eq!(gate.outcome, GateOutcome::Confirm);
    assert_eq!(gate.risk_class, RiskClass::Irreversible);
    assert!(gate.confirm_hash.is_some());
    assert!(!gate.reasons.is_empty());
    assert_eq!(gate.resolutions, vec![fuyaprotocol::Resolution::Confirm]);
}

#[test]
fn confirmation_binds_payload_hash() {
    let mut c = start();
    input(&mut c, "删掉它", 10);
    observe(&mut c, base_obs(1, 20));
    let i = intent("a1", 1, "delete", 1, r#"element_value("e2") == """#);
    let cmds = propose(&mut c, i.clone());
    let hash = confirm_hash(&cmds);
    // 错误哈希：确认失效，重新询问，不派发。
    let wrong = confirm(&mut c, "a1", "0000000000000000", true);
    assert!(dispatches(&wrong).is_empty());
    assert!(
        wrong
            .iter()
            .any(|c| matches!(c, CoreCommand::AskUser { .. }))
    );
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Approved);
    // 正确哈希：派发。
    let ok = confirm(&mut c, "a1", &hash, true);
    assert_eq!(dispatches(&ok).len(), 1);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);
    let _ = i;
}

#[test]
fn rejection_aborts_without_dispatch() {
    let mut c = start();
    input(&mut c, "删掉它", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(&mut c, intent("a1", 1, "delete", 1, "never"));
    let hash = confirm_hash(&cmds);
    let cmds = confirm(&mut c, "a1", &hash, false);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Aborted);
}

#[test]
fn confirmation_does_not_survive_steering() {
    let mut c = start();
    input(&mut c, "删掉它", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(&mut c, intent("a1", 1, "delete", 1, "never"));
    let hash = confirm_hash(&cmds);
    input(&mut c, "等等，别删", 30);
    let cmds = confirm(&mut c, "a1", &hash, true);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Aborted);
    assert_eq!(
        c.action("a1").unwrap().reason_code,
        Some(ReasonCode::StaleInstruction)
    );
}

#[test]
fn unknown_verb_denied_with_reason_and_resolution() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(&mut c, intent("a1", 1, "teleport", 1, "never"));
    assert!(dispatches(&cmds).is_empty());
    let rec = c.action("a1").unwrap();
    assert_eq!(rec.status, ActionStatus::Aborted);
    let gate = rec.gate_trace.last().unwrap();
    assert_eq!(gate.reason_code, ReasonCode::UnsupportedCapability);
    assert!(!gate.reasons.is_empty());
    assert!(!gate.resolutions.is_empty());
}

#[test]
fn missing_target_is_denied_not_silently_dropped() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let mut i = intent("a1", 1, "type", 1, "never");
    i.target.as_mut().unwrap().r#ref = Some("e999".into());
    let cmds = propose(&mut c, i);
    assert!(dispatches(&cmds).is_empty());
    let rec = c.action("a1").unwrap();
    assert_eq!(rec.reason_code, Some(ReasonCode::TargetNotFound));
    let gate = rec.gate_trace.last().unwrap();
    assert_eq!(gate.outcome, GateOutcome::Deny);
    assert!(!gate.resolutions.is_empty());
}

#[test]
fn disabled_element_is_denied() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let mut i = intent("a1", 1, "type", 1, "never");
    i.target.as_mut().unwrap().r#ref = Some("e4".into());
    propose(&mut c, i);
    assert_eq!(
        c.action("a1").unwrap().reason_code,
        Some(ReasonCode::ElementDisabled)
    );
}

fn point_intent(id: &str, rev: u64, obs_seq: u64) -> ActionIntent {
    let mut i = intent(id, rev, "click", obs_seq, "never");
    i.target = Some(Target {
        kind: TargetKind::Point,
        r#ref: None,
        label: None,
        role: None,
        app_id: None,
        point: Some(Rect {
            x: 10,
            y: 10,
            w: 1,
            h: 1,
        }),
    });
    i
}

#[test]
fn point_target_freshness_window_enforced() {
    let mut c = Core::with_freshness(250);
    c.apply(CoreEvent::StartTask {
        task_id: T.into(),
        ts: 0,
    })
    .unwrap();
    input(&mut c, "点这里", 10);
    observe(&mut c, base_obs(1, 1_000));
    // 观察年龄 250 ms：窗口内，允许。
    let cmds = propose_at(&mut c, point_intent("a1", 1, 1), Some(1_250));
    assert_eq!(dispatches(&cmds).len(), 1);
    // 观察年龄 251 ms：过期，要求重新观察，不派发。
    let cmds = propose_at(&mut c, point_intent("a2", 1, 1), Some(1_251));
    assert!(dispatches(&cmds).is_empty());
    let rec = c.action("a2").unwrap();
    assert_eq!(rec.status, ActionStatus::Proposed);
    assert_eq!(rec.reason_code, Some(ReasonCode::StaleObservation));
    let gate = rec.gate_trace.last().unwrap();
    assert_eq!(gate.outcome, GateOutcome::Rebind);
    assert!(!gate.resolutions.is_empty());
    assert!(
        cmds.iter()
            .any(|c| matches!(c, CoreCommand::RequestObservation { .. }))
    );

    // 新观察到达后，同一意图换新 id 可正常绑定投递。
    observe(&mut c, base_obs(2, 1_300));
    let cmds = propose_at(&mut c, point_intent("a3", 1, 2), Some(1_400));
    assert_eq!(dispatches(&cmds).len(), 1);
}

#[test]
fn late_receipt_is_dropped() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    let corr = dispatches(&cmds)[0].1;
    receipt(&mut c, corr, "a1", ReceiptStatus::Accepted);
    let before = c.late_events_dropped();
    // 重复/迟到的旧回执：不改变状态。
    receipt(&mut c, corr, "a1", ReceiptStatus::Rejected);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);
    assert_eq!(c.late_events_dropped(), before + 1);
    // 错误关联号：丢弃。
    receipt(&mut c, corr + 99, "a1", ReceiptStatus::Uncertain);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);
}

// ───────────── 结果未知不重试 / 幂等重试边界 ─────────────

#[test]
fn uncertain_never_auto_retries_even_for_idempotent() {
    for verb in ["type", "send", "delete", "read", "scroll"] {
        let mut c = start();
        input(&mut c, "x", 10);
        observe(&mut c, base_obs(1, 20));
        if verb == "send" || verb == "delete" {
            let cmds = propose(&mut c, intent("a1", 1, verb, 1, "never"));
            let hash = confirm_hash(&cmds);
            confirm(&mut c, "a1", &hash, true);
        } else {
            propose(
                &mut c,
                intent("a1", 1, verb, 1, r#"element_value("e2") == "x""#),
            );
        }
        assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);
        let cmds = receipt(&mut c, 1, "a1", ReceiptStatus::Uncertain);
        assert!(
            dispatches(&cmds).is_empty(),
            "verb {verb} must not retry on uncertain"
        );
        assert_eq!(c.action("a1").unwrap().status, ActionStatus::Uncertain);
        assert_eq!(
            c.action("a1").unwrap().reason_code,
            Some(ReasonCode::ResultUncertain)
        );
        assert!(cmds.iter().any(|c| matches!(
            c,
            CoreCommand::AskUser {
                kind: AskKind::Report,
                ..
            }
        )));
    }
}

#[test]
fn rejected_idempotent_retries_at_most_twice() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    propose(&mut c, intent("a1", 1, "scroll", 1, "never"));
    for attempt in 0..MAX_RETRIES {
        let corr = c.corr_id("a1").unwrap();
        let cmds = receipt(&mut c, corr, "a1", ReceiptStatus::Rejected);
        let d = dispatches(&cmds);
        assert_eq!(d.len(), 1, "idempotent verb retries");
        assert_ne!(d[0].1, corr, "retry gets a new correlation id");
        assert_eq!(c.action("a1").unwrap().status, ActionStatus::Dispatched);
        assert_eq!(c.action("a1").unwrap().attempts, attempt + 1);
    }
    // 第三次拒绝：不再重试。
    let corr = c.corr_id("a1").unwrap();
    let cmds = receipt(&mut c, corr, "a1", ReceiptStatus::Rejected);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Failed);
}

#[test]
fn cancel_between_retries_stops_retry() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    propose(&mut c, intent("a1", 1, "scroll", 1, "never"));
    let corr = c.corr_id("a1").unwrap();
    cancel(&mut c, 30);
    let cmds = receipt(&mut c, corr, "a1", ReceiptStatus::Rejected);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Failed);
}

#[test]
fn rejected_non_idempotent_fails_without_retry() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(&mut c, intent("a1", 1, "type", 1, "never"));
    let corr = dispatches(&cmds)[0].1;
    let cmds = receipt(&mut c, corr, "a1", ReceiptStatus::Rejected);
    assert!(dispatches(&cmds).is_empty());
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Failed);
}

#[test]
fn effect_signal_violated_fails() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    signal(&mut c, "a1", EffectKind::ValueReadback, None, true);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Failed);
}

// ───────────── 崩溃恢复与确定性 ─────────────

#[test]
fn crash_recovery_marks_dispatched_uncertain_and_keeps_verified() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    let mut after = base_obs(2, 30);
    after.tree.as_mut().unwrap().elements[1].value = Some("新".into());
    observe(&mut c, after);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Committed);
    // 第二个动作已派发、未核验时崩溃。
    let cmds = propose(
        &mut c,
        intent("a2", 1, "type", 2, r#"element_value("e2") == "新2""#),
    );
    assert_eq!(dispatches(&cmds).len(), 1);
    let snap = c.snapshot().unwrap();
    let mut restored = Core::restore(&snap).unwrap();
    assert_eq!(
        restored.action("a1").unwrap().status,
        ActionStatus::Committed
    );
    assert_eq!(
        restored.action("a2").unwrap().status,
        ActionStatus::Uncertain
    );
    assert_eq!(
        restored.action("a2").unwrap().reason_code,
        Some(ReasonCode::ResultUncertain)
    );
    // 恢复后不再自动重试；报告如实分栏。
    let report = restored.report();
    assert_eq!(report.verified, vec!["a1"]);
    assert_eq!(report.needs_review.len(), 1);
    assert_eq!(report.needs_review[0].action_id, "a2");
    // 迟到的 a2 回执不再改变状态。
    receipt(&mut restored, 2, "a2", ReceiptStatus::Accepted);
    assert_eq!(
        restored.action("a2").unwrap().status,
        ActionStatus::Uncertain
    );
}

#[test]
fn snapshot_roundtrip_preserves_commands_on_replay() {
    let script = || -> Vec<CoreEvent> {
        vec![
            CoreEvent::StartTask {
                task_id: T.into(),
                ts: 0,
            },
            CoreEvent::UserInput {
                task_id: T.into(),
                input: UserInput {
                    text: Some("x".into()),
                    source: InputSource::Keyboard,
                    ts: 10,
                },
            },
            CoreEvent::Observation {
                task_id: T.into(),
                observation: base_obs(1, 20),
            },
            CoreEvent::Proposal {
                task_id: T.into(),
                intent: intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
                ts: None,
            },
            CoreEvent::PlatformReceipt {
                task_id: T.into(),
                receipt: PlatformReceipt {
                    corr_id: 1,
                    action_id: "a1".into(),
                    status: ReceiptStatus::Accepted,
                    detail: None,
                    undo_kind: None,
                    ts: 30,
                },
            },
            CoreEvent::Cancel {
                task_id: T.into(),
                ts: 40,
            },
        ]
    };
    let run = |events: &[CoreEvent]| -> Vec<CoreCommand> {
        let mut c = Core::new();
        let mut all = Vec::new();
        for e in events {
            all.extend(c.apply(e.clone()).unwrap());
        }
        all
    };
    let events = script();
    let first = run(&events);
    let second = run(&events);
    assert_eq!(first, second, "same trace must produce same commands");
    // 第 4 条（取消）之前的命令与完整重放中对应段一致。
    let mut c = Core::new();
    let mut up_to_cancel = Vec::new();
    for (idx, e) in events.iter().enumerate() {
        if idx == 5 {
            break;
        }
        up_to_cancel.extend(c.apply(e.clone()).unwrap());
        if idx == 4 {
            let _snap = c.snapshot().unwrap();
        }
    }
    let snap = c.snapshot().unwrap();
    let cmds = c.apply(events[5].clone()).unwrap();
    let mut restored = Core::restore(&snap).unwrap();
    let recovered = restored.apply(events[5].clone()).unwrap();
    // 恢复后已派发未核验的动作变 uncertain，取消即如实汇报；完整重放里它仍是 dispatched 等待核验。
    assert_eq!(cmds.len(), 2);
    assert!(recovered.iter().any(|cmd| matches!(
        cmd,
        CoreCommand::EmitUI {
            view: fuyaprotocol::ViewKind::Report,
            ..
        }
    )));
    assert_eq!(
        restored.action("a1").unwrap().status,
        ActionStatus::Uncertain
    );
    let _ = (first, up_to_cancel);
}

#[test]
fn wrong_handle_and_empty_events_are_rejected_by_ffi() {
    // 由 fuyaffi 的集成测试覆盖；此处断言核心拒绝无任务事件与错任务事件。
    let mut c = Core::new();
    assert!(
        c.apply(CoreEvent::Cancel {
            task_id: T.into(),
            ts: 1
        })
        .is_err()
    );
    c.apply(CoreEvent::StartTask {
        task_id: T.into(),
        ts: 0,
    })
    .unwrap();
    assert!(
        c.apply(CoreEvent::Cancel {
            task_id: "other".into(),
            ts: 1
        })
        .is_err()
    );
    assert_eq!(c.late_events_dropped(), 1);
}

#[test]
fn unknown_fields_in_events_are_ignored() {
    let raw = r#"{"v":1,"body":{"type":"startTask","taskId":"t2","ts":0,"later":1}}"#;
    let ev: CoreEvent = fuyaprotocol::codec::decode_envelope(raw.as_bytes()).unwrap();
    let mut c = Core::new();
    c.apply(ev).unwrap();
    assert_eq!(c.instr_rev(), 0);
}

#[test]
fn dispatch_mode_default_is_background() {
    let mut c = start();
    input(&mut c, "x", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(
        &mut c,
        intent("a1", 1, "type", 1, r#"element_value("e2") == "新""#),
    );
    assert!(cmds.iter().any(|c| matches!(
        c,
        CoreCommand::Dispatch {
            mode: DispatchMode::Background,
            ..
        }
    )));
}

#[test]
fn cancel_report_emitted_when_nothing_in_flight() {
    let mut c = start();
    input(&mut c, "x", 5);
    let cmds = cancel(&mut c, 6);
    assert!(cmds.iter().any(|c| matches!(
        c,
        CoreCommand::EmitUI {
            view: fuyaprotocol::ViewKind::Report,
            ..
        }
    )));
}

// ───────────────────────────── 完成申报与撤销账本 ─────────────────────────────

fn claim(c: &mut Core, rev: u64) -> Vec<CoreCommand> {
    c.apply(CoreEvent::Claim {
        task_id: T.into(),
        instr_rev: rev,
        ts: 900,
    })
    .unwrap()
}

fn has_report(cmds: &[CoreCommand]) -> bool {
    cmds.iter().any(|c| {
        matches!(
            c,
            CoreCommand::EmitUI {
                view: ViewKind::Report,
                ..
            }
        )
    })
}

fn accept_with_undo(c: &mut Core, id: &str, undo: Option<&str>) {
    let corr_id = c.corr_id(id).unwrap();
    c.apply(CoreEvent::PlatformReceipt {
        task_id: T.into(),
        receipt: PlatformReceipt {
            corr_id,
            action_id: id.into(),
            status: ReceiptStatus::Accepted,
            detail: None,
            undo_kind: undo.map(str::to_owned),
            ts: 30,
        },
    })
    .unwrap();
}

/// 启动和撤销启动都绑定应用。窗口在切换应用后必然不同。
fn app_intent(id: &str, verb: &str, seq: u64, app: &str) -> ActionIntent {
    let mut i = intent(id, 1, verb, seq, &format!(r#"app_frontmost("{app}")"#));
    i.target = Some(Target {
        kind: TargetKind::App,
        app_id: Some(app.into()),
        r#ref: None,
        role: None,
        label: None,
        point: None,
    });
    i
}

/// 建一个已核验、可撤销的动作 a1。
fn committed(undo: Option<&str>) -> Core {
    let mut c = start();
    input(&mut c, "改值", 5);
    observe(&mut c, base_obs(1, 10));
    propose(&mut c, app_intent("a1", "open_app", 1, "com.x"));
    accept_with_undo(&mut c, "a1", undo);
    let mut o = base_obs(2, 40);
    o.app_id = "com.x".into();
    observe(&mut c, o);
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::Committed);
    c
}

fn undo_of(id: &str, target: &str) -> ActionIntent {
    let mut i = app_intent(id, "undo", 2, "com.y");
    i.params = [("actionId".to_owned(), target.to_owned())].into();
    i
}

#[test]
fn claim_of_done_waits_for_verification() {
    let mut c = start();
    input(&mut c, "打开", 5);
    observe(&mut c, base_obs(1, 10));
    propose(&mut c, app_intent("a1", "open_app", 1, "com.x"));
    assert!(!has_report(&claim(&mut c, 1)), "未核验不得出报告");
    accept_with_undo(&mut c, "a1", None);
    let mut o = base_obs(2, 40);
    o.app_id = "com.x".into();
    assert!(has_report(&observe(&mut c, o)));
}

#[test]
fn stale_claim_is_dropped() {
    let mut c = committed(None);
    input(&mut c, "改口", 50);
    assert!(!has_report(&claim(&mut c, 1)));
    assert!(has_report(&claim(&mut c, 2)));
}

#[test]
fn undo_goes_through_the_gate_once() {
    let mut c = committed(Some("quit_app"));
    assert_eq!(c.report().undoable, ["a1"]);
    assert_eq!(dispatches(&propose(&mut c, undo_of("u1", "a1"))).len(), 1);
    accept_with_undo(&mut c, "u1", None);
    let mut o = base_obs(3, 60);
    o.app_id = "com.y".into();
    observe(&mut c, o);
    assert_eq!(c.action("a1").unwrap().undone_by.as_deref(), Some("u1"));
    assert!(c.report().undoable.is_empty());
    assert!(dispatches(&propose(&mut c, undo_of("u2", "a1"))).is_empty());
}

#[test]
fn undo_without_a_way_back_is_refused() {
    let mut c = committed(None);
    assert!(c.report().undoable.is_empty());
    assert!(dispatches(&propose(&mut c, undo_of("u1", "a1"))).is_empty());
    assert!(dispatches(&propose(&mut c, undo_of("u2", "nope"))).is_empty());
}

#[test]
fn conjunction_needs_every_part() {
    let o = obs(
        1,
        1,
        1,
        vec![
            el("新表", "file", "", Some("h1 && x"), true),
            el("原件", "file", "", Some("h2"), true),
        ],
    );
    let ev = |s: &str| fuyacore::evaluate(s, &o);
    use fuyacore::Verdict::{Inconclusive, Verified, Violated};
    let a = r#"element_value("新表") == "h1 && x""#;
    assert_eq!(
        ev(&format!(r#"{a} && element_value("原件") == "h2""#)),
        Verified
    );
    assert_eq!(
        ev(&format!(r#"{a} && element_value("原件") == "变了""#)),
        Violated
    );
    assert_eq!(ev(&format!("{a} && 看起来没问题")), Inconclusive);
}

#[test]
fn clicking_a_consequential_label_needs_confirmation() {
    let click = |label: &str| {
        let mut i = intent("k", 1, "click", 1, "x");
        if let Some(t) = i.target.as_mut() {
            t.label = Some(label.into());
        }
        fuyacore::classify(&i)
    };
    for l in ["发送", "立即支付", "Submit order", "Reply All"] {
        assert_eq!(click(l), RiskClass::Irreversible, "{l}");
    }
    for l in ["删除", "Don't Save", "清空废纸篓"] {
        assert_eq!(click(l), RiskClass::Destructive, "{l}");
    }
    for l in ["下一步", "取消", "日历"] {
        assert_eq!(click(l), RiskClass::Navigate, "{l}");
    }
}

#[test]
fn pressing_return_in_a_chat_is_sending() {
    let press = |key: &str, into: &str| {
        let mut i = intent("k", 1, "press_key", 1, "x");
        i.params.insert("key".into(), key.into());
        i.params.insert("into".into(), into.into());
        fuyacore::classify(&i)
    };
    // 聊天框里的回车就是「发送」；看不出在哪儿按的，也按发送对待。
    assert_eq!(
        press("return", "AXTextArea 发给张三"),
        RiskClass::Irreversible
    );
    assert_eq!(press("return", ""), RiskClass::Irreversible);
    // 搜索框与地址栏里的回车只是去看。
    assert_eq!(press("return", "AXSearchField 搜索"), RiskClass::Navigate);
    assert_eq!(press("cmd+delete", ""), RiskClass::Destructive);
    assert_eq!(press("meta+delete+", ""), RiskClass::Destructive);
    assert_eq!(press("space", "AXButton 发送"), RiskClass::Irreversible);
    assert_eq!(press("escape", ""), RiskClass::Navigate);
    assert_eq!(press("cmd+f", ""), RiskClass::Navigate);
}

#[test]
fn english_risk_words_match_whole_words_only() {
    let click = |label: &str| {
        let mut i = intent("k", 1, "click", 1, "x");
        if let Some(t) = i.target.as_mut() {
            t.label = Some(label.into());
        }
        fuyacore::classify(&i)
    };
    for l in ["Border", "Postpone", "Sender name", "Composer"] {
        assert_eq!(click(l), RiskClass::Navigate, "{l}");
    }
}

#[test]
fn a_long_address_the_model_made_up_asks_first() {
    let go = |url: &str, origin: &str| {
        let mut i = intent("k", 1, "launch_url", 1, "x");
        i.params.insert("url".into(), url.into());
        i.params.insert("origin".into(), origin.into());
        fuyacore::classify(&i)
    };
    let long = format!("https://a.example/c?d={}", "x".repeat(120));
    assert_eq!(go(&long, "model"), RiskClass::Irreversible);
    assert_eq!(go(&long, "user"), RiskClass::Navigate);
    assert_eq!(
        go("https://a.example/s?q=天气", "model"),
        RiskClass::Navigate
    );
}

#[test]
fn everyday_keys_do_not_stop_to_ask_but_risky_ones_still_do() {
    let press = |key: &str, into: &str, app: &str| {
        let mut i = intent("k", 1, "press_key", 1, "x");
        i.target.as_mut().unwrap().app_id = Some(app.into());
        i.params.insert("key".into(), key.into());
        i.params.insert("into".into(), into.into());
        fuyacore::classify(&i)
    };
    // 正常退出：没保存的内容，应用自己会拦。注销整台电脑不是一回事。
    assert_eq!(
        press("cmd+q", "", "com.tencent.xinWeChat"),
        RiskClass::Navigate
    );
    assert_eq!(press("cmd+shift+q", "", "x"), RiskClass::Destructive);
    // 备忘录里回车是换行，微信里回车是发送。
    let note = press("return", "AXTextArea", "com.apple.Notes");
    assert!(matches!(note, RiskClass::Reversible));
    let chat = press("return", "AXTextArea", "com.tencent.xinWeChat");
    assert!(matches!(chat, RiskClass::Irreversible));
    let mail = press("cmd+return", "AXTextArea", "com.apple.Notes");
    assert!(matches!(mail, RiskClass::Irreversible));
    // 聊天框里 ⇧回车只是换行。
    let line = press("shift+return", "AXTextArea", "com.tencent.xinWeChat");
    assert!(matches!(line, RiskClass::Reversible));
    // 输入框里删一行撤得回来；文件列表里就是移到废纸篓。
    assert_eq!(
        press("cmd+delete", "AXTextArea", "x"),
        RiskClass::Reversible
    );
    assert_eq!(
        press("cmd+delete", "AXOutlineRow", "com.apple.finder"),
        RiskClass::Destructive
    );
}

#[test]
fn quitting_an_app_the_user_named_does_not_ask() {
    let i = intent("k", 1, "quit_app", 1, "x");
    assert_eq!(fuyacore::classify(&i), RiskClass::Navigate);
}

#[test]
fn all_sources_confirm_outward_and_destructive_actions() {
    let click = |label: &str, origin: &str| {
        let mut i = intent("k", 1, "click", 1, "x");
        i.target.as_mut().unwrap().label = Some(label.into());
        i.params.insert("origin".into(), origin.into());
        fuyacore::classify(&i)
    };
    assert_eq!(click("发送", "user"), RiskClass::Irreversible);
    assert_eq!(click("提交申请", "user"), RiskClass::Irreversible);
    assert_eq!(click("Pay", "user"), RiskClass::Irreversible);
    assert_eq!(click("发送", "model"), RiskClass::Irreversible);
    assert_eq!(click("删除", "user"), RiskClass::Destructive);
}

#[test]
fn cancelled_action_with_no_effect_still_reaches_its_deadline() {
    let mut c = start();
    input(&mut c, "按下", 10);
    observe(&mut c, base_obs(1, 20));
    let cmds = propose(&mut c, intent("a1", 1, "click", 1, "x"));
    let timer = cmds
        .iter()
        .find_map(|cmd| match cmd {
            CoreCommand::ScheduleTimer {
                timer_id, fire_at, ..
            } => Some(fuyaprotocol::TimerFired {
                timer_id: *timer_id,
                ts: *fire_at,
            }),
            _ => None,
        })
        .unwrap();
    receipt(
        &mut c,
        dispatches(&cmds)[0].1,
        "a1",
        ReceiptStatus::Accepted,
    );
    cancel(&mut c, 30);
    c.apply(CoreEvent::TimerFired {
        task_id: T.into(),
        timer,
    })
    .unwrap();
    assert_eq!(c.action("a1").unwrap().status, ActionStatus::NeedsReview);
    assert_eq!(
        c.report().needs_review[0].reason_code,
        ReasonCode::Cancelled
    );
}

#[test]
fn saving_a_sheet_copy_requires_review_and_keeps_undo() {
    let mut c = start();
    input(&mut c, "按编号填表", 10);
    observe(&mut c, base_obs(1, 20));
    let mut proposal = intent("batch", 1, "save", 1, r#"element_value("e2") == "done""#);
    proposal.params.insert("review".into(), "sheet".into());
    proposal
        .params
        .insert("sha256".into(), "content-digest".into());
    let pending = propose(&mut c, proposal);
    assert!(dispatches(&pending).is_empty());
    let hash = confirm_hash(&pending);
    assert_eq!(
        c.action("batch")
            .unwrap()
            .gate_trace
            .last()
            .unwrap()
            .risk_class,
        RiskClass::Reversible
    );
    assert_eq!(dispatches(&confirm(&mut c, "batch", &hash, true)).len(), 1);
}

fn editing() -> Core {
    let mut c = start();
    input(&mut c, "编辑标题", 10);
    observe(&mut c, base_obs(1, 20));
    c
}

#[test]
fn old_element_alias_never_rebinds_silently() {
    let mut leaked = Vec::new();
    for variant in ["window", "app", "focus", "label", "role", "same"] {
        let mut c = editing();
        let mut newer = base_obs(2, 50);
        match variant {
            "window" => newer.window_id = "w-2".into(),
            "app" => newer.app_id = "other".into(),
            "focus" => newer.focus_epoch += 1,
            "label" => newer.tree.as_mut().unwrap().elements[1].label = "收件人".into(),
            "role" => newer.tree.as_mut().unwrap().elements[1].role = "AXButton".into(),
            _ => {}
        }
        observe(&mut c, newer);
        if !dispatches(&propose(&mut c, intent("old", 1, "type", 1, "never"))).is_empty() {
            leaked.push(variant);
        }
        assert_eq!(
            dispatches(&propose(&mut c, intent("fresh", 1, "type", 2, "never"))).len(),
            1
        );
    }
    assert!(leaked.is_empty(), "stale aliases dispatched: {leaked:?}");
}

#[test]
fn element_requires_a_unique_matching_observed_identity() {
    let mut leaked = Vec::new();
    for variant in [
        "app",
        "label",
        "role",
        "missing",
        "empty",
        "duplicate",
        "future",
    ] {
        let mut c = editing();
        let mut i = intent("bad", 1, "type", 2, "never");
        let target = i.target.as_mut().unwrap();
        let mut newer = base_obs(2, 50);
        match variant {
            "app" => target.app_id = Some("other".into()),
            "label" => target.label = Some("收件人".into()),
            "role" => target.role = Some("AXButton".into()),
            "missing" => target.r#ref = None,
            "empty" => target.r#ref = Some(String::new()),
            "duplicate" => newer.tree.as_mut().unwrap().elements.push(el(
                "e2",
                "AXTextField",
                "同名",
                None,
                true,
            )),
            "future" => i = point_intent("bad", 1, 2),
            _ => unreachable!(),
        }
        observe(&mut c, newer);
        let ts = if variant == "future" { 49 } else { 50 };
        if !dispatches(&propose_at(&mut c, i, Some(ts))).is_empty() {
            leaked.push(variant);
        }
    }
    assert!(
        leaked.is_empty(),
        "identity mismatches dispatched: {leaked:?}"
    );
}

#[test]
fn confirmation_cannot_reanimate_an_expired_desktop() {
    let mut leaked = Vec::new();
    for variant in ["window", "restart", "permission"] {
        let mut c = editing();
        let hash = confirm_hash(&propose(&mut c, intent("send", 1, "send", 1, "never")));
        match variant {
            "window" => {
                let mut obs = base_obs(2, 30);
                obs.window_id = "w-2".into();
                observe(&mut c, obs);
            }
            "restart" => {
                c = Core::restore(&c.snapshot().unwrap()).unwrap();
                observe(&mut c, base_obs(1, 40));
            }
            _ => {
                c.apply(CoreEvent::PermissionChange {
                    task_id: T.into(),
                    change: fuyaprotocol::PermissionChange {
                        capability: "accessibility".into(),
                        granted: false,
                        ts: 35,
                    },
                })
                .unwrap();
            }
        }
        if !dispatches(&confirm(&mut c, "send", &hash, true)).is_empty() {
            leaked.push(variant);
        }
    }
    assert!(
        leaked.is_empty(),
        "expired confirmations dispatched: {leaked:?}"
    );
}

#[test]
fn no_reuse_of_an_observation_on_restart() {
    let c = editing();
    let mut restored = Core::restore(&c.snapshot().unwrap()).unwrap();
    assert!(dispatches(&propose(&mut restored, intent("a", 1, "type", 1, "never"))).is_empty());
}

#[test]
fn retry_also_rechecks_binding() {
    let mut c = editing();
    let corr = dispatches(&propose(&mut c, intent("a", 1, "read", 1, "never")))[0].1;
    let mut obs = base_obs(2, 30);
    obs.window_id = "w-2".into();
    observe(&mut c, obs);
    assert!(dispatches(&receipt(&mut c, corr, "a", ReceiptStatus::Rejected)).is_empty());
    assert!(c.action("a").unwrap().status.is_terminal());
}

#[test]
fn early_generic_observation_does_not_prove_an_unaccepted_edit() {
    let mut c = editing();
    let corr = dispatches(&propose(
        &mut c,
        intent("a", 1, "type", 1, r#"element_value("e2") == "新""#),
    ))[0]
        .1;
    let mut unrelated = base_obs(2, 30);
    unrelated.tree.as_mut().unwrap().elements[1].value = Some("新".into());
    observe(&mut c, unrelated);
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
    receipt(&mut c, corr, "a", ReceiptStatus::Rejected);
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Failed);
}

#[test]
fn revocation_discards_unpolled_commands_but_keeps_delivered_actions_pending() {
    for variant in ["stop", "revision", "restart", "permission"] {
        let mut c = editing();
        propose(&mut c, intent("sent", 1, "type", 1, "never"));
        let queue = propose(&mut c, intent("queued", 1, "type", 1, "never"));
        c.requeue(queue);
        let cmds = match variant {
            "stop" => cancel(&mut c, 30),
            "revision" => input(&mut c, "改口", 30),
            "restart" => c
                .apply(CoreEvent::StartTask {
                    task_id: "other".into(),
                    ts: 30,
                })
                .unwrap(),
            _ => c
                .apply(CoreEvent::PermissionChange {
                    task_id: T.into(),
                    change: fuyaprotocol::PermissionChange {
                        capability: "accessibility".into(),
                        granted: false,
                        ts: 30,
                    },
                })
                .unwrap(),
        };
        assert!(dispatches(&cmds).is_empty(), "{variant}");
        if variant != "restart" {
            assert_eq!(c.action("queued").unwrap().status, ActionStatus::Aborted);
            assert_eq!(c.action("sent").unwrap().status, ActionStatus::Dispatched);
        }
    }
}

#[test]
fn a_rebind_request_cannot_strand_the_final_report() {
    let mut c = editing();
    let mut i = intent("a", 1, "type", 1, "never");
    i.target.as_mut().unwrap().role = Some("AXCheckBox".into());
    propose(&mut c, i);
    assert!(has_report(&claim(&mut c, 1)));
    assert_eq!(c.report().failed_or_unexecuted[0].action_id, "a");
}

#[test]
fn unaccepted_signal_and_wrong_window_cannot_verify_a_field() {
    let mut c = editing();
    let corr = dispatches(&propose(
        &mut c,
        intent("a", 1, "type", 1, r#"element_value("e2") == "新""#),
    ))[0]
        .1;
    let mut o = base_obs(2, 30);
    o.tree.as_mut().unwrap().elements[1].value = Some("新".into());
    signal(
        &mut c,
        "a",
        EffectKind::ValueReadback,
        Some(o.clone()),
        false,
    );
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
    receipt(&mut c, corr, "a", ReceiptStatus::Accepted);
    o.window_id = "w-2".into();
    observe(&mut c, o);
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
    assert!(c.report().verified.is_empty());
}

#[test]
fn a_new_sample_retires_a_dispatch_which_the_host_has_never_seen() {
    let mut c = editing();
    let queue = propose(&mut c, intent("queued", 1, "type", 1, "never"));
    c.requeue(queue);
    let update = observe(&mut c, base_obs(2, 40));
    assert!(dispatches(&update).is_empty());
    assert_eq!(c.action("queued").unwrap().status, ActionStatus::Aborted);
    assert!(
        !update
            .iter()
            .any(|cmd| matches!(cmd, CoreCommand::ScheduleTimer { .. }))
    );
}

#[test]
fn permission_recovery_needs_both_fresh_input_and_a_new_grant() {
    let mut c = editing();
    let event = |granted| CoreEvent::PermissionChange {
        task_id: T.into(),
        change: fuyaprotocol::PermissionChange {
            capability: "accessibility".into(),
            granted,
            ts: 30,
        },
    };
    c.apply(event(false)).unwrap();
    input(&mut c, "继续", 40);
    observe(&mut c, base_obs(2, 45));
    assert!(dispatches(&propose(&mut c, intent("stale", 3, "type", 2, "never"))).is_empty());
    c.apply(event(true)).unwrap();
    observe(&mut c, base_obs(3, 50));
    assert_eq!(
        dispatches(&propose(&mut c, intent("fresh", 3, "type", 3, "never"))).len(),
        1
    );
}

#[test]
fn late_or_aliased_readback_cannot_settle_the_wrong_dispatch() {
    for variant in ["old", "foreign", "alias", "repeat", "future"] {
        let mut c = editing();
        let corr = dispatches(&propose_at(
            &mut c,
            intent("a", 1, "type", 1, r#"element_value("e2") == "新""#),
            Some(50),
        ))[0]
            .1;
        receipt(&mut c, corr, "a", ReceiptStatus::Accepted);
        let mut o = base_obs(2, 100);
        o.tree.as_mut().unwrap().elements[1].value = Some("新".into());
        match variant {
            "old" => o.captured_at = 40,
            "foreign" => o.window_id = "w-2".into(),
            "alias" => o.app_id = "wrong".into(),
            "repeat" => o.seq = 1,
            "future" => o.captured_at = 101,
            _ => unreachable!(),
        }
        signal(&mut c, "a", EffectKind::ValueReadback, Some(o), false);
        assert_eq!(
            c.action("a").unwrap().status,
            ActionStatus::Dispatched,
            "{variant}"
        );
    }
}
