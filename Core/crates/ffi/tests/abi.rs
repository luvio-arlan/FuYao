#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
//! T1：C ABI 边界契约——版本、缓冲区协商、错误码、完整往返、快照恢复。

use std::ffi::{CStr, CString, c_char};

use fuyaffi::{
    FUYA_ERR_EVENT, FUYA_ERR_HANDLE, FUYA_OK, fuya_core_create, fuya_core_destroy,
    fuya_core_last_error, fuya_core_poll_commands, fuya_core_restore, fuya_core_snapshot,
    fuya_core_submit_event, fuya_core_version,
};

fn version() -> String {
    let mut buf = [0 as c_char; 128];
    let n = unsafe { fuya_core_version(buf.as_mut_ptr(), buf.len()) };
    assert!(n > 0);
    unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_string_lossy()
        .into_owned()
}

fn submit(h: *mut fuyaffi::FuyacoreHandle, json: &str) -> (i32, String) {
    let mut err = [0 as c_char; 256];
    let rc = unsafe {
        fuya_core_submit_event(
            h,
            json.as_ptr().cast(),
            json.len(),
            err.as_mut_ptr(),
            err.len(),
        )
    };
    let msg = unsafe { CStr::from_ptr(err.as_ptr()) }
        .to_string_lossy()
        .into_owned();
    (rc, msg)
}

fn poll(h: *mut fuyaffi::FuyacoreHandle) -> String {
    let mut buf = vec![0u8; 2];
    let n = unsafe { fuya_core_poll_commands(h, buf.as_mut_ptr().cast(), buf.len()) };
    assert!(n > 2, "expected required length, got {n}");
    buf.resize(n as usize, 0);
    let n2 = unsafe { fuya_core_poll_commands(h, buf.as_mut_ptr().cast(), buf.len()) };
    if n2 != n {
        let mut b = [0i8; 4096];
        let n3 = unsafe { fuya_core_poll_commands(h, b.as_mut_ptr(), b.len()) };
        eprintln!("POLLDBG n={n} n2={n2} n3={n3} {:?}", unsafe {
            CStr::from_ptr(b.as_ptr())
        });
    }
    assert_eq!(n2, n);
    unsafe { CStr::from_ptr(buf.as_ptr().cast()) }
        .to_string_lossy()
        .into_owned()
}

#[test]
fn version_reports_abi_and_protocol() {
    assert_eq!(version(), r#"{"abi":10006,"protocol":1}"#);
    // 缓冲区不足时只返回所需长度，不写入。
    assert_eq!(unsafe { fuya_core_version(std::ptr::null_mut(), 0) }, 27);
}

#[test]
fn null_handles_are_rejected_without_crash() {
    assert_eq!(
        unsafe { fuya_core_poll_commands(std::ptr::null_mut(), std::ptr::null_mut(), 0) },
        FUYA_ERR_HANDLE
    );
    assert_eq!(
        unsafe { fuya_core_snapshot(std::ptr::null_mut(), std::ptr::null_mut(), 0) },
        FUYA_ERR_HANDLE
    );
    let (rc, _) = submit(std::ptr::null_mut(), "{}");
    assert_ne!(rc, FUYA_OK);
    unsafe { fuya_core_destroy(std::ptr::null_mut()) };
    let mut err = [0 as c_char; 64];
    assert_eq!(
        unsafe { fuya_core_last_error(std::ptr::null_mut(), err.as_mut_ptr(), err.len()) },
        0
    );
}

#[test]
fn malformed_and_wrong_version_inputs_are_rejected() {
    let h = fuya_core_create();
    assert!(!h.is_null());
    let (rc, msg) = submit(h, "not json");
    assert_eq!(rc, FUYA_ERR_EVENT);
    assert!(msg.contains("malformed"));
    let (rc, msg) = submit(h, r#"{"v":9,"body":{}}"#);
    assert_eq!(rc, FUYA_ERR_EVENT);
    assert!(msg.contains("version"));
    let (rc, msg) = submit(h, "");
    assert_eq!(rc, FUYA_ERR_EVENT);
    assert!(!msg.is_empty());
    // 非 UTF-8 字节
    let bad = [0xffu8, 0xfe];
    let rc = unsafe {
        fuya_core_submit_event(h, bad.as_ptr().cast(), bad.len(), std::ptr::null_mut(), 0)
    };
    assert_ne!(rc, FUYA_OK);
    unsafe { fuya_core_destroy(h) };
}

#[test]
fn events_before_task_start_and_wrong_task_fail_explicitly() {
    let h = fuya_core_create();
    let (rc, msg) = submit(
        h,
        r#"{"v":1,"body":{"type":"cancel","taskId":"t1","ts":1}}"#,
    );
    assert_eq!(rc, FUYA_ERR_EVENT);
    assert!(msg.contains("no active task"));
    assert_eq!(
        submit(
            h,
            r#"{"v":1,"body":{"type":"startTask","taskId":"t1","ts":0}}"#
        )
        .0,
        FUYA_OK
    );
    let (rc, msg) = submit(
        h,
        r#"{"v":1,"body":{"type":"cancel","taskId":"other","ts":1}}"#,
    );
    assert_eq!(rc, FUYA_ERR_EVENT);
    assert!(msg.contains("active task"));
    unsafe { fuya_core_destroy(h) };
}

#[test]
fn cstr_entry_matches_slice_entry() {
    let h = fuya_core_create();
    let ev = CString::new(r#"{"v":1,"body":{"type":"startTask","taskId":"t1","ts":0}}"#).unwrap();
    let rc =
        unsafe { fuyaffi::fuya_core_submit_event_cstr(h, ev.as_ptr(), std::ptr::null_mut(), 0) };
    assert_eq!(rc, FUYA_OK);
    let cmds = poll(h);
    assert!(cmds.contains(r#""type":"emitUI""#));
    assert_eq!(
        submit(
            h,
            r#"{"v":1,"body":{"type":"startTask","taskId":"t1","ts":0}}"#
        )
        .0,
        FUYA_OK
    );
    let _ = poll(h);
    unsafe { fuya_core_destroy(h) };
}

fn submit_json(h: *mut fuyaffi::FuyacoreHandle, body: serde_json::Value) -> i32 {
    let env = serde_json::json!({ "v": 1, "body": body });
    submit(h, &env.to_string()).0
}

#[test]
fn full_roundtrip_and_snapshot_restore_across_abi() {
    let h = fuya_core_create();
    assert_eq!(
        submit_json(
            h,
            serde_json::json!({"type": "startTask", "taskId": "t1", "ts": 0})
        ),
        FUYA_OK
    );
    let _ = poll(h);
    assert_eq!(
        submit_json(
            h,
            serde_json::json!({
                "type": "userInput", "taskId": "t1",
                "input": {"text": "打开日历和备忘录", "source": "voice", "ts": 10}
            })
        ),
        FUYA_OK
    );
    let _ = poll(h);
    assert_eq!(
        submit_json(
            h,
            serde_json::json!({
                "type": "observation", "taskId": "t1",
                "observation": {
                    "seq": 1, "capturedAt": 20, "focusEpoch": 1,
                    "appId": "com.apple.Notes", "windowId": "w-1", "scope": "window",
                    "tree": {
                        "elements": [{"id": "e1", "role": "AXButton", "label": "备注", "enabled": true,
                                      "actions": ["AXPress"], "bounds": {"x": 0, "y": 0, "w": 10, "h": 10}, "depth": 0}],
                        "completeness": "complete", "covers": ["window:w-1"]
                    }
                }
            })
        ),
        FUYA_OK
    );
    let _ = poll(h);
    assert_eq!(
        submit_json(
            h,
            serde_json::json!({
                "type": "proposal", "taskId": "t1",
                "intent": {
                    "id": "a1", "taskId": "t1", "instrRev": 1, "verb": "delete",
                    "target": {"kind": "element", "ref": "e1"}, "params": {},
                    "expectedEffect": "never", "basis": {"obsSeq": 1, "instrRev": 1}
                }
            })
        ),
        FUYA_OK
    );
    let cmds = poll(h);
    assert!(cmds.contains(r#""type":"askUser""#));
    assert!(cmds.contains("confirmHash"));
    // 快照 → 恢复到新句柄 → 快照内容一致；新句柄不重放旧命令。
    let mut snap = vec![0i8; 4096];
    let n = unsafe { fuya_core_snapshot(h, snap.as_mut_ptr(), snap.len()) };
    assert!(n > 0 && (n as usize) <= snap.len());
    let restored = unsafe { fuya_core_restore(snap.as_ptr(), (n - 1) as usize) };
    assert!(!restored.is_null());
    let mut snap2 = vec![0i8; 4096];
    let n2 = unsafe { fuya_core_snapshot(restored, snap2.as_mut_ptr(), snap2.len()) };
    assert_eq!(&snap[..n as usize], &snap2[..n2 as usize]);
    let mut small = [0 as c_char; 16];
    let n3 = unsafe { fuya_core_poll_commands(restored, small.as_mut_ptr(), small.len()) };
    assert_eq!(n3, 3, "empty command list is [] + NUL");
    assert_eq!(unsafe { CStr::from_ptr(small.as_ptr()) }.to_str(), Ok("[]"));
    assert!(unsafe { fuya_core_restore(std::ptr::null(), 0) }.is_null());
    let bad = b"not a snapshot";
    assert!(unsafe { fuya_core_restore(bad.as_ptr().cast(), bad.len()) }.is_null());
    unsafe { fuya_core_destroy(restored) };
    unsafe { fuya_core_destroy(h) };
}

#[test]
fn header_and_exports_stay_in_sync() {
    let header = include_str!("../include/fuyacore.h");
    for sym in [
        "fuya_core_create",
        "fuya_core_destroy",
        "fuya_core_version",
        "fuya_motion_range",
        "fuya_core_submit_event",
        "fuya_core_submit_event_cstr",
        "fuya_core_poll_commands",
        "fuya_core_snapshot",
        "fuya_core_restore",
        "fuya_core_last_error",
        "fuya_skill_call",
        "fuya_report_call",
        "fuya_string_free",
        "fuya_agent_create",
        "fuya_agent_destroy",
        "fuya_agent_call",
        "fuya_agent_observe",
        "fuya_agent_feed",
    ] {
        assert!(header.contains(sym), "header missing {sym}");
    }
    assert!(header.contains("FUYA_ABI_VERSION 10006"));
    assert!(header.contains("FUYA_ERR_EVENT (-2)"));
}

fn skill(req: &str) -> serde_json::Value {
    let p = unsafe { fuyaffi::fuya_skill_call(req.as_ptr().cast(), req.len()) };
    let out = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
    unsafe { fuyaffi::fuya_string_free(p) };
    serde_json::from_str(&out).unwrap()
}

#[test]
fn skill_calls_answer_or_explain() {
    let r = skill(
        r#"{"op":"parse","text":"打开日历","context":{"apps":[{"id":"cal","names":["日历"]}]}}"#,
    );
    assert_eq!(r["ok"]["commands"][0]["appId"], "cal");
    let r = skill(
        r#"{"op":"quotes","materials":[{"name":"a.txt","text":"供应商：甲乙\n品名  数量  单价（不含税）  税率\n纸  1 包  10  13%\n"}],"lens":{"sort":"landed"}}"#,
    );
    assert_eq!(r["ok"]["missingShipping"][0], "甲乙");
    assert!(skill("{}")["error"].is_string());
    assert!(skill(r#"{"op":"nope"}"#)["error"].is_string());
}

#[test]
fn agent_handle_round_trips_json_and_survives_garbage() {
    let take = |p: *mut std::ffi::c_char| {
        let out = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
        unsafe { fuyaffi::fuya_string_free(p) };
        serde_json::from_str::<serde_json::Value>(&out).unwrap()
    };
    let a = fuyaffi::fuya_agent_create();
    let call = |s: &str| take(unsafe { fuyaffi::fuya_agent_call(a, s.as_ptr().cast(), s.len()) });
    assert!(call(r#"{"op":"habits"}"#).get("ok").is_some());
    assert!(call("垃圾").get("error").is_some());
    // 没选模型就造不出请求。
    assert!(call(r#"{"op":"request"}"#).get("error").is_some());
    let junk = [0xff_u8, 0, 0xfe];
    let fed = take(unsafe { fuyaffi::fuya_agent_feed(a, junk.as_ptr().cast(), junk.len()) });
    assert_eq!(fed, serde_json::json!([]));
    let none =
        take(unsafe { fuyaffi::fuya_agent_call(std::ptr::null_mut(), "{}".as_ptr().cast(), 2) });
    assert!(none.get("error").is_some());
    unsafe { fuyaffi::fuya_agent_destroy(a) };
    unsafe { fuyaffi::fuya_agent_destroy(std::ptr::null_mut()) };
}

#[test]
fn sheet_inputs_are_bounded_and_results_are_owned_as_a_unit() {
    use fuyaffi::{fuya_sheet_call, fuya_sheet_free};
    use std::ptr::null;
    for (len, expected) in [(0, "workbook"), (usize::MAX, "limit")] {
        // An oversize or empty input is rejected before accessing any memory.
        let r = unsafe { fuya_sheet_call(null(), 0, null(), len, null(), 0) };
        assert_eq!(r.len, 0);
        assert!(r.bytes.is_null());
        assert!(!r.json.is_null());
        let msg = unsafe { CStr::from_ptr(r.json).to_str().unwrap() };
        assert!(msg.contains(expected), "{msg}");
        unsafe { fuya_sheet_free(r) };
    }
}

#[test]
fn observation_frame_agrees_with_json_and_invalid_frames_leave_state_untouched() {
    let take = |p: *mut std::ffi::c_char| {
        assert!(!p.is_null());
        let out = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
        unsafe { fuyaffi::fuya_string_free(p) };
        serde_json::from_str::<serde_json::Value>(&out).unwrap()
    };
    fn text(frame: &mut Vec<u8>, s: &str) {
        frame.extend_from_slice(&(s.len() as u32).to_le_bytes());
        frame.extend_from_slice(s.as_bytes());
    }
    let handle = fuyaffi::fuya_agent_create();
    let observe = |frame: &[u8]| {
        take(unsafe { fuyaffi::fuya_agent_observe(handle, frame.as_ptr(), frame.len()) })
    };
    let mut frame = b"FYO1".to_vec();
    frame.extend_from_slice(&1u32.to_le_bytes());
    frame.push(0);
    for s in ["Forms", "📋 results", "abc"] {
        text(&mut frame, s);
    }
    let start = frame.len();
    frame.extend_from_slice(&0u32.to_le_bytes());
    frame.push(45);
    for s in ["AXTextField", "姓名", "A\u{0}B", "input"] {
        text(&mut frame, s);
    }
    let first = observe(&frame);
    assert_eq!(first["ok"]["changed"], true);
    assert_eq!(first["ok"]["focus"]["label"], "姓名");
    for n in 0..frame.len() {
        assert_eq!(
            observe(&frame[..n])["error"],
            "invalid_observation",
            "n={n}"
        );
    }
    for (i, v) in [
        (0, 0),
        (4, 0),
        (7, 0xff),
        (8, 2),
        (12, 0xff),
        (start, 1),
        (start + 4, 255),
        (start + 5, 255),
        (start + 9, 0xff),
    ] {
        let mut invalid = frame.clone();
        invalid[i] = v;
        assert_eq!(observe(&invalid)["error"], "invalid_observation", "i={i}");
    }
    let mut trailing = frame.clone();
    trailing.push(1);
    assert_eq!(observe(&trailing)["error"], "invalid_observation");
    assert_eq!(
        take(unsafe { fuyaffi::fuya_agent_observe(handle, std::ptr::null(), 12) })["error"],
        "invalid_observation"
    );
    assert!(
        take(unsafe {
            fuyaffi::fuya_agent_observe(std::ptr::null_mut(), frame.as_ptr(), frame.len())
        })["error"]
            .is_string()
    );
    let json=serde_json::json!({"op":"observe","windowKey":"abc","snapshot":{"app":"Forms","window":"📋 results",
    "elements":[{"role":"AXTextField","label":"姓名","value":"A\u{0}B","ident":"input","shown":true,"enabled":true,"edit":true,"focused":true}]}}).to_string();
    let same = take(unsafe { fuyaffi::fuya_agent_call(handle, json.as_ptr().cast(), json.len()) });
    assert_eq!(same["ok"]["changed"], false);
    assert_eq!(same, observe(&frame));
    unsafe { fuyaffi::fuya_agent_destroy(handle) };
}

#[test]
fn unpolled_commands_survive_foreign_events_but_not_local_cancellation() {
    use serde_json::json;
    for foreign in [true, false] {
        let h = fuya_core_create();
        for event in [
            json!({"type":"startTask","taskId":"t","ts":0}),
            json!({"type":"userInput","taskId":"t","input":{"source":"keyboard","ts":10}}),
            json!({"type":"observation","taskId":"t","observation":{"seq":1,"capturedAt":20,"focusEpoch":1,"appId":"app","windowId":"w","scope":"window"}}),
            json!({"type":"proposal","taskId":"t","intent":{"id":"a","taskId":"t","instrRev":1,"verb":"open_app","target":{"kind":"app","appId":"other"},"params":{},"expectedEffect":"never","basis":{"obsSeq":1,"instrRev":1}}}),
        ] {
            assert_eq!(submit_json(h, event), FUYA_OK);
        }
        let result = submit_json(
            h,
            json!({"type":"cancel","taskId": if foreign {"other"} else {"t"},"ts":40}),
        );
        assert_eq!(result == FUYA_OK, !foreign);
        let commands = poll(h);
        assert_eq!(
            commands.contains(r#""type":"dispatch""#),
            foreign,
            "{commands}"
        );
        unsafe { fuya_core_destroy(h) };
    }
}

#[test]
fn sampled_frame_roundtrips_locally_and_rejects_replays_atomically() {
    use serde_json::{Value, json};
    let take = |p: *mut std::ffi::c_char| {
        assert!(!p.is_null());
        let out = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
        unsafe { fuyaffi::fuya_string_free(p) };
        serde_json::from_str::<Value>(&out).unwrap()
    };
    let agent = fuyaffi::fuya_agent_create();
    let observe = |frame: &[u8]| {
        take(unsafe { fuyaffi::fuya_agent_observe(agent, frame.as_ptr(), frame.len()) })
    };
    let call = |op: Value| {
        let s = op.to_string();
        take(unsafe { fuyaffi::fuya_agent_call(agent, s.as_ptr().cast(), s.len()) })
    };
    let packet = |id: u64, at: u64, key: &str| {
        let mut frame = b"FYO2".to_vec();
        frame.extend(1u32.to_le_bytes());
        frame.push(0);
        let string = |dst: &mut Vec<u8>, s: &str| {
            dst.extend((s.len() as u32).to_le_bytes());
            dst.extend(s.as_bytes());
        };
        for s in ["表单", "练习", key] {
            string(&mut frame, s);
        }
        frame.extend(0u32.to_le_bytes());
        frame.push(45);
        for s in ["AXTextField", "姓名", "旧", "editor"] {
            string(&mut frame, s);
        }
        for n in [id, at, 663_114_761, 42] {
            frame.extend(n.to_le_bytes());
        }
        frame.extend(1u32.to_le_bytes());
        frame
    };
    let sample = json!({"frameId":9,"capturedAt":3700,"instance":663114761,"focusEpoch":42,"maskRev":1,"windowId":"secretlocal"});
    let frame = packet(9, 3700, "secretlocal");
    let initial = observe(&frame);
    assert_eq!(initial["ok"]["sample"], sample, "{initial}");
    assert_eq!(initial["ok"]["changed"], true);
    let fresh = packet(10, 3701, "secretlocal");
    for n in 0..fresh.len() {
        assert_eq!(observe(&fresh[..n])["error"], "invalid_observation", "{n}");
    }
    for mut broken in [
        packet(0, 3701, "other"),
        packet(10, 3701, ""),
        packet(10, 3701, "bad key"),
        packet(10, 3701, &"x".repeat(129)),
    ] {
        assert_eq!(observe(&broken)["error"], "invalid_observation");
        broken.push(0);
        assert_eq!(observe(&broken)["error"], "invalid_observation");
    }
    for offset in [1, 4, 12, 20, 28, 36] {
        let mut bad = fresh.clone();
        let n = bad.len();
        bad[n - offset] = if offset == 1 { 0xff } else { 0 };
        if offset == 20 || offset == 28 {
            bad[n - offset..n - offset + 8].fill(0);
        }
        assert_eq!(
            observe(&bad)["error"],
            "invalid_observation",
            "offset {offset}"
        );
    }
    for old in [
        packet(9, 3702, "other"),
        packet(11, 3600, "other"),
        frame.clone(),
    ] {
        assert_eq!(observe(&old)["error"], "stale_observation");
    }
    let bind = json!({"op":"bind","step":{"do":"open_app","app":"Calendar"}});
    assert_eq!(call(bind.clone())["ok"]["sample"], sample);
    assert_eq!(observe(&fresh)["ok"]["changed"], false);
    assert_eq!(call(bind)["ok"]["sample"]["frameId"], 10);
    call(
        json!({"op":"configure","profile":{"id":"t","dialect":"chat","baseUrl":"https://example.invalid","model":"test","vision":false,"plan":false},"trusted":true}),
    );
    call(json!({"op":"begin","text":"查看姓名","fresh":true,"screen":true}));
    let result = call(json!({"op":"request"}));
    assert!(result["ok"].is_object(), "{result}");
    let request = result.to_string();
    for marker in [
        "secretlocal",
        "663114761",
        "frameId",
        "focusEpoch",
        "maskRev",
    ] {
        assert!(!request.contains(marker), "{marker}");
    }
    // A v1 empty window can clear the host view but cannot rewind the v2 clock.
    let clear =
        call(json!({"op":"observe","windowKey":"","snapshot":{"app":"none","elements":[]}}));
    assert!(clear["ok"].is_object());
    assert_eq!(observe(&frame)["error"], "stale_observation");
    // Even if AX returns the same document handle and label, a process relaunch
    // invalidates old publications independently of the window key.
    let next = packet(11, 3702, "secretlocal");
    assert_eq!(observe(&next)["ok"]["changed"], true);
    let mut relaunch = packet(12, 3703, "secretlocal");
    let pos = relaunch.len() - 20;
    relaunch[pos] ^= 1;
    assert_eq!(observe(&relaunch)["ok"]["changed"], true);
    unsafe { fuyaffi::fuya_agent_destroy(agent) };
}
