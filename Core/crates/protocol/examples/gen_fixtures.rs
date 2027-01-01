#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines
)]
//! 生成黄金样例到 `fixtures/protocol/`。契约变更时重新运行并审阅 diff：
//! `cargo run -p fuyaprotocol --example gen_fixtures`

use std::collections::BTreeMap;
use std::path::PathBuf;

use fuyaprotocol::{
    ActionIntent, ActionRecord, ActionStatus, Basis, Completeness, CoreCommand, CoreEvent,
    DispatchMode, Element, Envelope, GateDecision, GateOutcome, InputSource, Observation,
    PlatformReceipt, ReasonCode, ReceiptStatus, Rect, Resolution, RiskClass, Scope, SemanticTree,
    Target, TargetKind, TaskReport, UserInput,
};

fn write<T: serde::Serialize>(name: &str, value: &T) {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../fixtures/protocol");
    let _ = std::fs::create_dir_all(&dir);
    let mut s = serde_json::to_string_pretty(value).unwrap_or_default();
    s.push('\n');
    std::fs::write(dir.join(name), s).unwrap_or_else(|e| panic!("write {name}: {e}"));
}

fn main() {
    let s = |v: &str| v.to_owned();

    let observation = Observation {
        seq: 42,
        captured_at: 1_700_000_000_000,
        focus_epoch: 3,
        app_id: s("com.apple.Notes"),
        window_id: s("w-1"),
        scope: Scope::Window,
        tree: Some(SemanticTree {
            elements: vec![
                Element {
                    id: s("e0"),
                    role: s("AXWindow"),
                    subrole: None,
                    label: s("备忘录"),
                    value: None,
                    enabled: true,
                    actions: vec![],
                    bounds: Rect {
                        x: 100,
                        y: 100,
                        w: 900,
                        h: 600,
                    },
                    parent: None,
                    depth: 0,
                },
                Element {
                    id: s("e1"),
                    role: s("AXTextField"),
                    subrole: None,
                    label: s("标题"),
                    value: Some(s("会议待办")),
                    enabled: true,
                    actions: vec![s("AXPress"), s("AXSetValue")],
                    bounds: Rect {
                        x: 120,
                        y: 140,
                        w: 400,
                        h: 24,
                    },
                    parent: Some(s("e0")),
                    depth: 1,
                },
            ],
            completeness: Completeness::Complete,
            covers: vec![s("window:w-1")],
        }),
        frame_digest: None,
    };
    write("observation.json", &observation);

    let mut params = BTreeMap::new();
    params.insert(s("text"), s("单价 128 元，税率 13%，运费未写"));

    let intent = ActionIntent {
        id: s("a-7"),
        task_id: s("6f1c2a54-3f0e-4d2b-9a51-1f5f3f0e8b21"),
        instr_rev: 2,
        verb: s("type"),
        target: Some(Target {
            kind: TargetKind::Element,
            r#ref: Some(s("e1")),
            label: Some(s("备注")),
            role: Some(s("AXTextField")),
            app_id: Some(s("com.apple.Notes")),
            point: None,
        }),
        params,
        expected_effect: s(r#"element_value("e1") == "单价 128 元，税率 13%，运费未写""#),
        risk_hint: Some(RiskClass::Reversible),
        basis: Basis {
            obs_seq: 42,
            instr_rev: 2,
        },
    };
    write("action_intent.json", &intent);

    let event = CoreEvent::UserInput {
        task_id: s("6f1c2a54-3f0e-4d2b-9a51-1f5f3f0e8b21"),
        input: UserInput {
            text: Some(s("打开日历和备忘录")),
            source: InputSource::Voice,
            ts: 1_700_000_000_100,
        },
    };
    write("event_user_input.json", &Envelope::new(&event));

    let receipt_event = CoreEvent::PlatformReceipt {
        task_id: s("6f1c2a54-3f0e-4d2b-9a51-1f5f3f0e8b21"),
        receipt: PlatformReceipt {
            corr_id: 1,
            action_id: s("a-7"),
            status: ReceiptStatus::Accepted,
            detail: None,
            undo_kind: None,
            ts: 1_700_000_000_120,
        },
    };
    write(
        "event_platform_receipt.json",
        &Envelope::new(&receipt_event),
    );

    let cmd = CoreCommand::Dispatch {
        action_id: s("a-7"),
        verb: "type".into(),
        bound_target: Target {
            kind: TargetKind::Element,
            r#ref: Some(s("e1")),
            label: Some(s("备注")),
            role: Some(s("AXTextField")),
            app_id: Some(s("com.apple.Notes")),
            point: None,
        },
        params: intent.params.clone(),
        corr_id: 1,
        mode: DispatchMode::Background,
        expected_effect: intent.expected_effect.clone(),
    };
    write("command_dispatch.json", &cmd);

    let decision = GateDecision {
        action_id: s("a-9"),
        outcome: GateOutcome::Confirm,
        reason_code: ReasonCode::ConfirmationRequired,
        reasons: vec![s("该动作会外发或删除内容，需你确认对象、范围与后果")],
        resolutions: vec![Resolution::Confirm],
        risk_class: RiskClass::Irreversible,
        confirm_hash: Some(s("9f3a1c2b7d4e5f60")),
    };
    write("gate_decision.json", &decision);

    let record = ActionRecord {
        action_id: s("a-7"),
        status: ActionStatus::Committed,
        reason_code: None,
        gate_trace: vec![],
        bound_target: None,
        dispatched_at: Some(1_700_000_000_121),
        effect_evidence: Some(s("obs:43")),
        payload_hash: Some(intent.payload_hash()),
        attempts: 0,
        undo_kind: None,
        undone_by: None,
    };
    write("action_record.json", &record);

    let report = TaskReport {
        task_id: s("6f1c2a54-3f0e-4d2b-9a51-1f5f3f0e8b21"),
        verified: vec![s("a-7")],
        needs_review: vec![],
        failed_or_unexecuted: vec![],
        irreversible: vec![],
        undoable: vec![],
    };
    write("task_report.json", &report);
}
