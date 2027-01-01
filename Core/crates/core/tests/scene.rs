//! No desktop or model. Submit exactly the JSON envelope bodies used by the Swift host.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
use fuyacore::Core;
use fuyaprotocol::{ActionStatus, CoreEvent};
use serde_json::{Value, json};

fn step(c: &mut Core, event: Value) -> Vec<Value> {
    let event: CoreEvent = serde_json::from_value(event).unwrap();
    c.apply(event)
        .unwrap()
        .into_iter()
        .map(|v| serde_json::to_value(v).unwrap())
        .collect()
}

fn start() -> Core {
    let mut c = Core::new();
    step(
        &mut c,
        json!({"type":"startControl","taskId":"t","version":2,"ts":1}),
    );
    step(
        &mut c,
        json!({"type":"userInput","taskId":"t","input":{"source":"keyboard","text":"输入名字","ts":2}}),
    );
    c
}

fn anchor(frame: u64, at: u64) -> Value {
    json!({"sample":{"frameId":frame,"capturedAt":at,"instance":9,"windowId":"w1","focusEpoch":4,"maskRev":1},"objectId":"field-A"})
}

fn obs(seq: u64, at: u64, value: &str) -> Value {
    json!({"seq":seq,"capturedAt":at,"focusEpoch":4,"appId":"app","windowId":"w1","scope":"window",
        "tree":{"completeness":"partial","covers":["e1"],"elements":[{"id":"e1","role":"AXTextField","label":"标题","value":value,"enabled":true,"actions":[],"bounds":{"x":1,"y":2,"w":30,"h":15},"depth":0}]}})
}

fn proposal() -> Value {
    json!({"type":"sceneProposal","taskId":"t","ts":2005,
        "intent":{"id":"a","taskId":"t","instrRev":1,"verb":"type","target":{"kind":"element","appId":"app","role":"AXTextField","label":"标题","ref":"e1"},
          "params":{"text":"北岸"},"expectedEffect":r#"element_value("e1") == "北岸""#,"basis":{"obsSeq":2,"instrRev":1}},
        "observation":obs(2,2000,"旧"), "binding":{"source":anchor(1,10),"live":anchor(3,2000)}})
}

fn issue(c: &mut Core) -> Value {
    let cmds = step(c, proposal());
    assert!(!cmds.iter().any(|v| v["type"] == "dispatch"));
    let cmd = cmds
        .iter()
        .find(|v| v["type"] == "controlDispatch")
        .expect("no v2 permit");
    assert_eq!(cmd["dispatch"]["type"], "dispatch");
    let p = &cmd["permit"];
    assert_eq!(p["taskId"], "t");
    assert_eq!(p["instrRev"], 1);
    assert_eq!(p["actionId"], "a");
    assert_eq!(p["corrId"], cmd["dispatch"]["corrId"]);
    assert_eq!(p["anchor"], anchor(3, 2000));
    assert!(p["epoch"].as_u64().unwrap() > 0);
    assert!(p["expiresAt"].as_u64().unwrap() > 2005);
    assert!(!p["payloadHash"].as_str().unwrap().is_empty());
    p.clone()
}

fn accept(c: &mut Core) {
    step(
        c,
        json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"a","corrId":1,"status":"accepted","ts":2020}}),
    );
}

fn readback() -> Value {
    json!({"type":"sceneEffect","taskId":"t","corrId":1,"instrRev":1,"anchor":anchor(5,2050),
        "signal":{"actionId":"a","kind":"value_readback","observed":obs(3,2050,"北岸"),"ts":2060}})
}

#[test]
fn source_may_be_old_only_after_a_fresh_read_of_that_object() {
    let mut c = start();
    issue(&mut c);
    accept(&mut c);
    step(&mut c, readback());
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Committed);
}

fn dispatched(cmds: &[Value]) -> bool {
    cmds.iter()
        .any(|v| v["type"] == "dispatch" || v["type"] == "controlDispatch")
}

#[test]
fn every_identity_and_freshness_dimension_is_checked_before_issue() {
    for (field, value) in [
        ("/binding/live/objectId", json!("field-B")),
        ("/binding/source/objectId", json!("")),
        ("/binding/live/sample/windowId", json!("w2")),
        ("/binding/source/sample/instance", json!(10)),
        ("/binding/source/sample/maskRev", json!(0)),
        ("/binding/live/sample/frameId", json!(1)),
        ("/binding/source/sample/capturedAt", json!(2001)),
        ("/ts", json!(2251)),
        ("/ts", json!(1999)),
        ("/observation/appId", json!("other")),
        ("/observation/windowId", json!("other")),
        ("/observation/focusEpoch", json!(9)),
        ("/observation/capturedAt", json!(2005)),
        ("/observation/seq", json!(4)),
        ("/observation/tree/elements/0/enabled", json!(false)),
    ] {
        let mut c = start();
        let mut p = proposal();
        *p.pointer_mut(field).unwrap() = value;
        let cmds = step(&mut c, p);
        assert!(!dispatched(&cmds), "{field}");
        assert!(
            c.action("a")
                .is_some_and(|r| r.status.is_terminal() || r.status == ActionStatus::Proposed),
            "{field}"
        );
    }
}

#[test]
fn explicit_fields_can_survive_expected_focus_movement_but_keys_cannot() {
    for (verb, kind, ok) in [
        ("type", "element", true),
        ("press_key", "app", false),
        ("type", "app", false),
        ("click", "point", false),
    ] {
        let mut p = proposal();
        p["binding"]["source"]["sample"]["focusEpoch"] = json!(2);
        p["intent"]["verb"] = json!(verb);
        p["intent"]["target"]["kind"] = json!(kind);
        p["intent"]["params"]["key"] = json!("left");
        assert_eq!(dispatched(&step(&mut start(), p)), ok, "{verb} {kind}");
    }
}

#[test]
fn cannot_downgrade_or_prove_a_sampled_edit_with_legacy_messages() {
    let mut c = start();
    step(
        &mut c,
        json!({"type":"observation","taskId":"t","observation":obs(1,50,"旧")}),
    );
    let mut old = proposal();
    old["type"] = json!("proposal");
    old["intent"]["id"] = json!("old");
    old["intent"]["basis"]["obsSeq"] = json!(1);
    assert!(!dispatched(&step(&mut c, old)));
    issue(&mut c);
    accept(&mut c);
    step(
        &mut c,
        json!({"type":"observation","taskId":"t","observation":obs(3,2040,"北岸")}),
    );
    let mut legacy = readback();
    legacy["type"] = json!("effectSignal");
    step(&mut c, legacy);
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
}

#[test]
fn only_the_same_correlation_revision_object_and_fresh_readback_settle() {
    for (field, value) in [
        ("/corrId", json!(2)),
        ("/instrRev", json!(2)),
        ("/anchor/objectId", json!("field-B")),
        ("/anchor/sample/windowId", json!("w2")),
        ("/anchor/sample/instance", json!(10)),
        ("/anchor/sample/maskRev", json!(2)),
        ("/anchor/sample/frameId", json!(3)),
        ("/anchor/sample/capturedAt", json!(2040)),
        ("/signal/observed/seq", json!(2)),
        ("/signal/ts", json!(2025)),
        ("/signal/observed/appId", json!("other")),
        ("/signal/observed/windowId", json!("w2")),
    ] {
        let mut c = start();
        issue(&mut c);
        step(&mut c, readback());
        assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
        accept(&mut c);
        let mut bad = readback();
        *bad.pointer_mut(field).unwrap() = value;
        step(&mut c, bad);
        assert_eq!(
            c.action("a").unwrap().status,
            ActionStatus::Dispatched,
            "{field}"
        );
        step(&mut c, readback());
        assert_eq!(
            c.action("a").unwrap().status,
            ActionStatus::Committed,
            "{field}"
        );
    }
}

fn approval(c: &mut Core) -> Value {
    let mut p = proposal();
    p["intent"]["verb"] = json!("send");
    let commands = step(c, p);
    assert!(!dispatched(&commands));
    let hash = &commands.iter().find(|v| v["type"] == "askUser").unwrap()["payload"]["confirmHash"];
    json!({"type":"confirmScene","taskId":"t","actionId":"a","confirmHash":hash,"ts":5005,
       "live":anchor(5,5000),"observation":obs(3,5000,"旧")})
}

#[test]
fn a_long_confirmation_refreshes_the_original_binding_only() {
    for variant in [
        "valid",
        "focus",
        "object",
        "window",
        "process",
        "reused",
        "late",
        "other-observation",
    ] {
        let mut c = start();
        let mut reply = approval(&mut c);
        match variant {
            "focus" => {
                reply["live"]["sample"]["focusEpoch"] = json!(8);
                reply["observation"]["focusEpoch"] = json!(8);
            }
            "object" => reply["live"]["objectId"] = json!("field-B"),
            "window" => reply["live"]["sample"]["windowId"] = json!("w2"),
            "process" => reply["live"]["sample"]["instance"] = json!(10),
            "reused" => reply["live"]["sample"]["frameId"] = json!(3),
            "late" => reply["ts"] = json!(5251),
            "other-observation" => {
                step(
                    &mut c,
                    json!({"type":"observation","taskId":"t","observation":obs(4,4900,"旧")}),
                );
            }
            _ => {}
        }
        let result = step(&mut c, reply.clone());
        assert_eq!(dispatched(&result), variant == "valid", "{variant}");
        assert!(!dispatched(&step(&mut c, reply)));
    }
}

#[test]
fn bare_approval_never_issues_a_scene_permit() {
    let mut c = start();
    let mut reply = approval(&mut c);
    reply["type"] = json!("confirmReply");
    reply["approved"] = json!(true);
    reply["ts"] = json!(2010);
    assert!(!dispatched(&step(&mut c, reply)));
    assert!(c.action("a").unwrap().status.is_terminal());
}

#[test]
fn early_and_expired_results_are_not_success() {
    for variant in ["early-accept", "early-read", "expired", "early-timer"] {
        let mut c = start();
        let permit = issue(&mut c);
        let deadline = permit["expiresAt"].as_u64().unwrap();
        let mut signal = readback();
        if variant == "early-accept" {
            step(
                &mut c,
                json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"a","corrId":1,"status":"accepted","ts":2004}}),
            );
        } else {
            accept(&mut c);
        }
        match variant {
            "early-read" => {
                signal["anchor"]["sample"]["capturedAt"] = json!(2019);
                signal["signal"]["observed"]["capturedAt"] = json!(2019);
            }
            "expired" => signal["signal"]["ts"] = json!(deadline + 1),
            "early-timer" => {
                let events = step(
                    &mut c,
                    json!({"type":"timerFired","taskId":"t","timer":{"timerId":1,"ts":2025}}),
                );
                assert!(
                    events
                        .iter()
                        .any(|v| v["type"] == "scheduleTimer" && v["fireAt"] == deadline)
                );
                assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
                continue;
            }
            _ => {}
        }
        step(&mut c, signal);
        assert!(c.report().verified.is_empty(), "{variant}");
    }
}

#[test]
fn late_results_after_a_revision_reconcile_only_the_old_action() {
    let mut c = start();
    let p = issue(&mut c);
    step(
        &mut c,
        json!({"type":"userInput","taskId":"t","input":{"source":"keyboard","text":"改写城市","ts":2010}}),
    );
    accept(&mut c);
    let mut next = proposal();
    next["intent"]["id"] = json!("b");
    next["intent"]["instrRev"] = json!(2);
    next["intent"]["basis"] = json!({"instrRev":2,"obsSeq":3});
    next["ts"] = json!(2035);
    next["observation"] = obs(3, 2030, "旧");
    next["binding"]["live"] = anchor(4, 2030);
    let commands = step(&mut c, next);
    let new = &commands
        .iter()
        .find(|v| v["type"] == "controlDispatch")
        .unwrap()["permit"];
    assert!(new["epoch"].as_u64().unwrap() > p["epoch"].as_u64().unwrap());
    step(
        &mut c,
        json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"b","corrId":2,"status":"accepted","ts":2040}}),
    );
    let mut late = readback();
    late["signal"]["observed"]["seq"] = json!(4);
    let mut wrong = late.clone();
    wrong["signal"]["actionId"] = json!("b");
    step(&mut c, wrong);
    step(&mut c, late);
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Committed);
    assert_eq!(c.action("b").unwrap().status, ActionStatus::Dispatched);
}

#[test]
fn field_undo_is_bound_to_the_exact_original_object() {
    for variation in ["valid", "different", "generic"] {
        let mut c = start();
        issue(&mut c);
        step(
            &mut c,
            json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"a","corrId":1,"status":"accepted","ts":2020,"undoKind":"restore_text"}}),
        );
        step(&mut c, readback());
        let mut undo = proposal();
        undo["ts"] = json!(2110);
        undo["observation"] = obs(4, 2100, "北岸");
        undo["intent"]["id"] = json!("u");
        undo["intent"]["verb"] = json!("undo");
        undo["intent"]["params"] = json!({"actionId":"a"});
        undo["intent"]["basis"]["obsSeq"] = json!(4);
        undo["binding"]["live"] = anchor(6, 2100);
        undo["intent"]["expectedEffect"] = json!(r#"element_value("e1") == "旧""#);
        if variation == "different" {
            undo["binding"]["source"]["objectId"] = json!("other");
            undo["binding"]["live"]["objectId"] = json!("other");
        } else if variation == "generic" {
            undo["type"] = json!("proposal");
            undo["intent"]["target"] = json!({"kind":"app","appId":"app"});
            undo["intent"]["basis"]["obsSeq"] = json!(2);
        }
        assert_eq!(
            dispatched(&step(&mut c, undo)),
            variation == "valid",
            "{variation}"
        );
    }
}

#[test]
fn window_resize_cannot_escape_binding_by_calling_it_an_app_action() {
    let mut c = start();
    step(
        &mut c,
        json!({"type":"observation","taskId":"t","observation":obs(1,50,"旧")}),
    );
    let mut old = proposal();
    old["type"] = json!("proposal");
    old["intent"]["verb"] = json!("arrange_window");
    old["intent"]["target"] = json!({"kind":"app","appId":"app"});
    old["intent"]["basis"]["obsSeq"] = json!(1);
    assert!(!dispatched(&step(&mut c, old)));
}
