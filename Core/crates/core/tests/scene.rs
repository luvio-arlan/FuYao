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
        json!({"type":"startControl","taskId":"t","version":3,"ts":1}),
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
        .expect("no v3 permit");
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
    assert!(granted(c, claim_request(&cmds, 2006)));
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
fn unobservable_click_is_final_without_a_retry_a_timeout_or_a_late_commit() {
    let mut c = start();
    let mut event = proposal();
    event["intent"]["verb"] = json!("click");
    event["intent"]["params"] = json!({});
    event["intent"]["target"]["role"] = json!("AXButton");
    event["observation"]["tree"]["elements"][0]["role"] = json!("AXButton");
    let issued = step(&mut c, event);
    assert!(granted(&mut c, claim_request(&issued, 2006)));
    for event in [
        json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"a","corrId":1,"status":"uncertain","ts":2020}}),
        readback(),
        json!({"type":"timerFired","taskId":"t","timer":{"timerId":1,"ts":5010}}),
    ] {
        assert!(!dispatched(&step(&mut c, event)));
        assert_eq!(c.action("a").unwrap().status, ActionStatus::Uncertain);
        assert!(c.report().verified.is_empty());
        assert_eq!(c.report().needs_review.len(), 1);
    }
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
    assert!(granted(&mut c, claim_request(&commands, 2036)));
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

fn claim_request(commands: &[Value], ts: u64) -> Value {
    let issued = commands
        .iter()
        .find(|v| v["type"] == "controlDispatch")
        .unwrap();
    json!({"type":"claimControl","taskId":"t","permit":issued["permit"],"payload":issued["dispatch"],"ts":ts})
}

fn granted(c: &mut Core, request: Value) -> bool {
    let event: CoreEvent = serde_json::from_value(request).unwrap();
    c.apply(event).is_ok_and(|out| out.is_empty())
}

#[test]
fn hold_leaves_the_full_verification_window_after_release() {
    let mut failures = vec![];
    for verb in ["press_key", "click"] {
        for hold in [3000u64, 5000] {
            let mut c = start();
            let mut event = proposal();
            event["intent"]["verb"] = json!(verb);
            event["intent"]["params"] = json!({"hold":hold.to_string(),"key":"left"});
            let issued = step(&mut c, event);
            let permit = &issued
                .iter()
                .find(|o| o["type"] == "controlDispatch")
                .unwrap()["permit"];
            let at = permit["expiresAt"].as_u64().unwrap();
            if at != hold.saturating_add(5005)
                || !issued
                    .iter()
                    .any(|o| o["type"] == "scheduleTimer" && o["fireAt"] == at)
            {
                failures.push((verb, hold, at.saturating_sub(2005)));
                continue;
            }
            assert!(granted(&mut c, claim_request(&issued, 2006)));
            step(
                &mut c,
                json!({"type":"timerFired","taskId":"t","timer":{"timerId":1,"ts":5005}}),
            );
            assert_eq!(c.action("a").unwrap().status, ActionStatus::Dispatched);
            step(
                &mut c,
                json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"a","corrId":1,"status":"accepted","ts":hold.saturating_add(2020)}}),
            );
            let mut e = readback();
            e["anchor"] = anchor(5, hold.saturating_add(2050));
            e["signal"]["observed"] = obs(3, hold.saturating_add(2050), "北岸");
            e["signal"]["ts"] = json!(hold.saturating_add(2060));
            step(&mut c, e);
            assert_eq!(c.action("a").unwrap().status, ActionStatus::Committed);
        }
    }
    assert!(failures.is_empty(), "verb, hold, deadline: {failures:?}");
}

#[test]
fn invalid_hold_never_becomes_a_short_press_or_an_unbounded_lease() {
    for hold in [
        "-1",
        "",
        "0",
        "199",
        "5001",
        "99999999999999999999",
        "1e3",
        "+3000",
        "0200",
    ] {
        let mut event = proposal();
        event["intent"]["verb"] = json!("press_key");
        event["intent"]["params"] = json!({"hold":hold,"key":"left"});
        assert!(!dispatched(&step(&mut start(), event)), "{hold}");
    }
}

#[test]
fn a_polled_but_unclaimed_edit_cannot_have_been_accepted() {
    let mut c = start();
    assert!(dispatched(&step(&mut c, proposal())));
    accept(&mut c);
    step(&mut c, readback());
    assert_ne!(c.action("a").unwrap().status, ActionStatus::Committed);
    step(&mut c, json!({"type":"cancel","taskId":"t","ts":2061}));
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Aborted);
}

#[test]
fn exactly_one_matching_claim_is_accepted() {
    let mut c = start();
    let request = claim_request(&step(&mut c, proposal()), 2010);
    for (field, value) in [
        ("/permit/taskId", json!("other")),
        ("/permit/epoch", json!(79)),
        ("/permit/instrRev", json!(4)),
        ("/permit/corrId", json!(34)),
        ("/permit/actionId", json!("b")),
        ("/permit/issuedAt", json!(2006)),
        ("/permit/expiresAt", json!(3008)),
        ("/permit/anchor/objectId", json!("b")),
        ("/permit/payloadHash", json!("other")),
        ("/payload/verb", json!("click")),
        ("/payload/params/text", json!("东岸")),
        ("/payload/boundTarget/ref", json!("other")),
        ("/payload/expectedEffect", json!("true")),
        ("/payload/corrId", json!(81)),
        ("/payload/actionId", json!("other")),
        ("/ts", json!(2004)),
        ("/ts", json!(2251)),
        ("/ts", request["permit"]["expiresAt"].clone()),
    ] {
        let mut wrong = request.clone();
        *wrong.pointer_mut(field).unwrap() = value;
        assert!(!granted(&mut c, wrong), "{field}");
    }
    assert!(granted(&mut c, request.clone()));
    assert!(!granted(&mut c, request.clone()));
    step(
        &mut c,
        json!({"type":"platformReceipt","taskId":"t","receipt":{"actionId":"a","corrId":1,"status":"accepted","ts":2009}}),
    );
    step(&mut c, readback());
    assert_ne!(c.action("a").unwrap().status, ActionStatus::Committed);
    accept(&mut c);
    step(&mut c, readback());
    assert_eq!(c.action("a").unwrap().status, ActionStatus::Committed);
    assert!(!granted(&mut c, request));
}

#[test]
fn polled_command_cannot_outlive_stop_revision_observation_expiry_or_restart() {
    for barrier in [
        "stop",
        "input",
        "observation",
        "timer",
        "restart",
        "replace",
    ] {
        let mut c = start();
        let request = claim_request(&step(&mut c, proposal()), 2020);
        let next = match barrier {
            "stop" => json!({"type":"cancel","taskId":"t","ts":2010}),
            "input" => {
                json!({"type":"userInput","taskId":"t","input":{"source":"keyboard","text":"改口","ts":2010}})
            }
            "observation" => {
                json!({"type":"observation","taskId":"t","observation":obs(3,2010,"新")})
            }
            "timer" => json!({"type":"timerFired","taskId":"t","timer":{"timerId":1,"ts":20000}}),
            "replace" => json!({"type":"startControl","taskId":"next","version":3,"ts":2010}),
            _ => {
                c = Core::restore(&c.snapshot().unwrap()).unwrap();
                assert!(!granted(&mut c, request));
                continue;
            }
        };
        step(&mut c, next);
        assert!(!granted(&mut c, request), "{barrier}");
        if matches!(barrier, "stop" | "input" | "timer") {
            assert_eq!(
                c.action("a").unwrap().status,
                ActionStatus::Aborted,
                "{barrier}"
            );
        }
    }
}

#[test]
fn task_aba_or_restoring_a_permission_does_not_revive_the_old_offer() {
    for permission in [true, false] {
        let mut c = start();
        let request = claim_request(&step(&mut c, proposal()), 2010);
        if permission {
            for allowed in [false, true] {
                step(
                    &mut c,
                    json!({"type":"permissionChange","taskId":"t","change":{"ts":2006,"capability":"AX","granted":allowed}}),
                );
            }
        } else {
            for id in ["next", "t"] {
                step(
                    &mut c,
                    json!({"type":"startControl","taskId":id,"version":3,"ts":1}),
                );
            }
            step(
                &mut c,
                json!({"type":"userInput","taskId":"t","input":{"source":"keyboard","text":"输入名字","ts":2}}),
            );
            let issued = step(&mut c, proposal());
            assert!(!granted(&mut c, request.clone()));
            assert!(granted(&mut c, claim_request(&issued, 2010)));
        }
        assert!(!granted(&mut c, request));
    }
}

#[test]
fn an_old_host_cannot_take_unclaimed_commands_from_a_new_core() {
    let mut c = Core::new();
    let legacy: CoreEvent =
        serde_json::from_value(json!({"type":"startControl","taskId":"t","version":2,"ts":1}))
            .unwrap();
    assert!(c.apply(legacy).is_err());
    assert!(c.poll_commands().is_empty());
}

#[test]
fn new_control_session_preserves_host_revocations() {
    let mut c = start();
    step(
        &mut c,
        json!({"type":"permissionChange","taskId":"t","change":{"ts":6,"capability":"AX","granted":false}}),
    );
    for id in ["next", "t"] {
        step(
            &mut c,
            json!({"type":"startControl","taskId":id,"version":3,"ts":7}),
        );
    }
    step(
        &mut c,
        json!({"type":"userInput","taskId":"t","input":{"source":"keyboard","text":"输入名字","ts":8}}),
    );
    assert!(!dispatched(&step(&mut c, proposal())));
}
