#![cfg(feature = "test-support")]
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
//! T1 契约测试：协议类型与 `fixtures/protocol/` 黄金样例逐字节一致，版本检查生效。

use fuyaprotocol::{
    ActionIntent, ActionRecord, CoreCommand, CoreEvent, Envelope, GateDecision, Observation,
    PROTOCOL_VERSION, TaskReport, codec, golden,
};

#[test]
fn golden_observation_matches() {
    golden::assert_matches_fixture::<Observation>("protocol/observation.json");
}

#[test]
fn golden_intent_matches() {
    golden::assert_matches_fixture::<ActionIntent>("protocol/action_intent.json");
}

#[test]
fn golden_gate_decision_matches() {
    golden::assert_matches_fixture::<GateDecision>("protocol/gate_decision.json");
}

#[test]
fn golden_record_matches() {
    golden::assert_matches_fixture::<ActionRecord>("protocol/action_record.json");
}

#[test]
fn golden_report_matches() {
    golden::assert_matches_fixture::<TaskReport>("protocol/task_report.json");
}

#[test]
fn golden_events_and_commands_match() {
    golden::assert_matches_fixture::<Envelope<CoreEvent>>("protocol/event_user_input.json");
    golden::assert_matches_fixture::<Envelope<CoreEvent>>("protocol/event_platform_receipt.json");
    golden::assert_matches_fixture::<CoreCommand>("protocol/command_dispatch.json");
}

#[test]
fn envelope_rejects_unknown_major_version() {
    let bad = format!(
        r#"{{"v":{},"body":{{"type":"cancel","taskId":"t","ts":1}}}}"#,
        PROTOCOL_VERSION + 1
    );
    let err = codec::decode_envelope::<CoreEvent>(bad.as_bytes()).unwrap_err();
    assert_eq!(
        err,
        codec::CodecError::UnsupportedVersion(PROTOCOL_VERSION + 1)
    );
}

#[test]
fn envelope_ignores_unknown_optional_fields() {
    let raw = r#"{"v":1,"body":{"type":"cancel","taskId":"t","ts":1,"futureField":true}}"#;
    let ev: CoreEvent = codec::decode_envelope(raw.as_bytes()).unwrap();
    assert!(matches!(ev, CoreEvent::Cancel { .. }));
}

#[test]
fn envelope_roundtrip() {
    let ev = CoreEvent::StartTask {
        task_id: "t".into(),
        ts: 5,
    };
    let bytes = codec::encode_envelope(&ev).unwrap();
    assert_eq!(codec::decode_envelope::<CoreEvent>(&bytes).unwrap(), ev);
}
