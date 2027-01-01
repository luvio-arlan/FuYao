//! 实验 B：协议编码对照 —— Protobuf（prost）对比 JSON（serde_json）。
//!
//! 样本为三种典型消息：语义树观察（约 60 个元素）、动作意图、派发命令。
//! 口径：编码后字节数 + 单线程编解码耗时（中位数/P95，纳秒）。

use std::collections::BTreeMap;
use std::time::Instant;

use crate::abi::{LatencySummary, summarize};
use fuyaprotocol::{
    ActionIntent, Basis, CoreCommand, DispatchMode, Element, Observation, Rect, Scope,
    SemanticTree, Target, TargetKind,
};

pub mod pb {
    include!(concat!(env!("OUT_DIR"), "/fuya.m0.rs"));
}

pub fn sample_elements(n: usize) -> Vec<Element> {
    (0..n)
        .map(|i| Element {
            id: format!("e{i}"),
            role: ["AXButton", "AXStaticText", "AXTextField", "AXRow", "AXCell"][i % 5].to_owned(),
            subrole: None,
            label: format!("导出报价单 第{}行 供应商报价明细", i + 1),
            value: if i % 5 == 2 {
                Some(format!("¥{}.00", 100 + i * 7))
            } else {
                None
            },
            enabled: i % 11 != 0,
            actions: if i % 5 == 2 {
                vec![]
            } else {
                vec!["AXPress".to_owned()]
            },
            bounds: Rect {
                #[expect(clippy::cast_possible_truncation)]
                x: (i as i32 % 6) * 160,
                #[expect(clippy::cast_possible_truncation)]
                y: (i as i32 / 6) * 28,
                w: 152,
                h: 24,
            },
            parent: if i == 0 { None } else { Some("e0".to_owned()) },
            #[expect(clippy::cast_possible_truncation)]
            depth: (i % 6) as u16 + 1,
        })
        .collect()
}

pub fn sample_observation(n: usize) -> Observation {
    Observation {
        seq: 42,
        captured_at: 1_700_000_000_000,
        focus_epoch: 3,
        app_id: "com.apple.iWork.Numbers".to_owned(),
        window_id: "w-77".to_owned(),
        scope: Scope::Window,
        tree: Some(SemanticTree {
            elements: sample_elements(n),
            completeness: fuyaprotocol::Completeness::Complete,
            covers: vec!["window:w-77".to_owned()],
        }),
        frame_digest: None,
    }
}

pub fn sample_intent() -> ActionIntent {
    let mut params = BTreeMap::new();
    params.insert(
        "text".to_owned(),
        "含税到手价 = 单价 × (1 + 税率) + 运费；运费缺失标待确认".to_owned(),
    );
    params.insert("replace".to_owned(), "true".to_owned());
    ActionIntent {
        id: "a-12".to_owned(),
        task_id: "6f1c2a54-3f0e-4d2b-9a51-1f5f3f0e8b21".to_owned(),
        instr_rev: 4,
        verb: "type".to_owned(),
        target: Some(Target {
            kind: TargetKind::Element,
            r#ref: Some("e42".to_owned()),
            label: Some("含税到手价".to_owned()),
            role: Some("AXTextField".to_owned()),
            app_id: Some("com.apple.iWork.Numbers".to_owned()),
            point: None,
        }),
        params,
        expected_effect:
            r#"element_value("e42") == "含税到手价 = 单价 × (1 + 税率) + 运费；运费缺失标待确认""#
                .to_owned(),
        risk_hint: Some(fuyaprotocol::RiskClass::Reversible),
        basis: Basis {
            obs_seq: 42,
            instr_rev: 4,
        },
    }
}

fn to_pb_rect(r: &Rect) -> pb::Rect {
    pb::Rect {
        x: r.x,
        y: r.y,
        w: r.w,
        h: r.h,
    }
}

fn to_pb_obs(o: &Observation) -> pb::Observation {
    let tree = o.tree.as_ref().map(|t| pb::SemanticTree {
        elements: t
            .elements
            .iter()
            .map(|e| pb::Element {
                id: e.id.clone(),
                role: e.role.clone(),
                label: e.label.clone(),
                value: e.value.clone(),
                enabled: e.enabled,
                actions: e.actions.clone(),
                bounds: Some(to_pb_rect(&e.bounds)),
                parent: e.parent.clone(),
                depth: u32::from(e.depth),
            })
            .collect(),
        completeness: u32::from(t.completeness == fuyaprotocol::Completeness::Complete),
        covers: t.covers.clone(),
    });
    pb::Observation {
        seq: o.seq,
        captured_at: o.captured_at,
        focus_epoch: o.focus_epoch,
        app_id: o.app_id.clone(),
        window_id: o.window_id.clone(),
        scope: 1,
        tree,
        frame_digest: o.frame_digest.clone(),
    }
}

fn to_pb_intent(i: &ActionIntent) -> pb::ActionIntent {
    pb::ActionIntent {
        id: i.id.clone(),
        task_id: i.task_id.clone(),
        instr_rev: i.instr_rev,
        verb: i.verb.clone(),
        target: i.target.as_ref().map(|t| pb::Target {
            kind: 0,
            r#ref: t.r#ref.clone(),
            label: t.label.clone(),
            role: t.role.clone(),
            app_id: t.app_id.clone(),
            point: None,
        }),
        params: i
            .params
            .iter()
            .map(|(k, v)| pb::MapEntry {
                key: k.clone(),
                value: v.clone(),
            })
            .collect(),
        expected_effect: i.expected_effect.clone(),
        risk_hint: i.risk_hint.map(|r| r as u32),
        basis_obs_seq: i.basis.obs_seq,
        basis_instr_rev: i.basis.instr_rev,
    }
}

fn to_pb_dispatch(c: &CoreCommand) -> Option<pb::Dispatch> {
    let CoreCommand::Dispatch {
        action_id,
        bound_target,
        params,
        corr_id,
        mode,
        ..
    } = c
    else {
        return None;
    };
    Some(pb::Dispatch {
        action_id: action_id.clone(),
        bound_target: Some(pb::Target {
            kind: 0,
            r#ref: bound_target.r#ref.clone(),
            label: bound_target.label.clone(),
            role: bound_target.role.clone(),
            app_id: bound_target.app_id.clone(),
            point: None,
        }),
        params: params
            .iter()
            .map(|(k, v)| pb::MapEntry {
                key: k.clone(),
                value: v.clone(),
            })
            .collect(),
        corr_id: *corr_id,
        mode: if *mode == DispatchMode::Background {
            0
        } else {
            1
        },
    })
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct CodecRow {
    pub kind: &'static str,
    pub json_bytes: usize,
    pub protobuf_bytes: usize,
    pub json_encode: LatencySummary,
    pub json_decode: LatencySummary,
    pub pb_encode: LatencySummary,
    pub pb_decode: LatencySummary,
}

fn measure<F: FnMut()>(iters: usize, mut f: F) -> LatencySummary {
    let mut xs = Vec::with_capacity(iters);
    for _ in 0..iters {
        let t0 = Instant::now();
        f();
        xs.push(u64::try_from(t0.elapsed().as_nanos()).unwrap_or(u64::MAX));
    }
    summarize(xs)
}

#[allow(clippy::too_many_arguments)]
fn row<T, P, E, D, PE, PD>(
    kind: &'static str,
    iters: usize,
    native: &T,
    pbmsg: &P,
    mut jenc: E,
    mut jdec: D,
    mut penc: PE,
    mut pdec: PD,
) -> Result<CodecRow, String>
where
    E: FnMut(&T) -> Vec<u8>,
    D: FnMut(&[u8]),
    PE: FnMut(&P) -> Vec<u8>,
    PD: FnMut(&[u8]),
{
    let json = jenc(native);
    let protobuf = penc(pbmsg);
    let json_encode = measure(iters, || {
        let _ = jenc(native);
    });
    let json_decode = measure(iters, || jdec(&json));
    let pb_encode = measure(iters, || {
        let _ = penc(pbmsg);
    });
    let pb_decode = measure(iters, || pdec(&protobuf));
    Ok(CodecRow {
        kind,
        json_bytes: json.len(),
        protobuf_bytes: protobuf.len(),
        json_encode,
        json_decode,
        pb_encode,
        pb_decode,
    })
}

/// 运行编码对照。`iters` 为每个样本每种操作的重复次数。
pub fn run(iters: usize, elements: usize) -> Result<Vec<CodecRow>, String> {
    let obs = sample_observation(elements);
    let obs_pb = to_pb_obs(&obs);
    let obs_row = row(
        "observation_window_60",
        iters,
        &obs,
        &obs_pb,
        |o| serde_json::to_vec(o).unwrap_or_default(),
        |b| {
            let _ = serde_json::from_slice::<Observation>(b);
        },
        |p| {
            use prost::Message;
            let mut v = Vec::new();
            let _ = p.encode(&mut v);
            v
        },
        |b| {
            use prost::Message;
            let _ = pb::Observation::decode(b);
        },
    )?;

    let intent = sample_intent();
    let intent_pb = to_pb_intent(&intent);
    let intent_row = row(
        "action_intent_type",
        iters,
        &intent,
        &intent_pb,
        |i| serde_json::to_vec(i).unwrap_or_default(),
        |b| {
            let _ = serde_json::from_slice::<ActionIntent>(b);
        },
        |p| {
            use prost::Message;
            let mut v = Vec::new();
            let _ = p.encode(&mut v);
            v
        },
        |b| {
            use prost::Message;
            let _ = pb::ActionIntent::decode(b);
        },
    )?;

    let dispatch = CoreCommand::Dispatch {
        action_id: "a-12".to_owned(),
        verb: "set_value".to_owned(),
        bound_target: Target {
            kind: TargetKind::Element,
            r#ref: Some("e42".to_owned()),
            label: Some("含税到手价".to_owned()),
            role: Some("AXTextField".to_owned()),
            app_id: Some("com.apple.iWork.Numbers".to_owned()),
            point: None,
        },
        params: sample_intent().params,
        corr_id: 7,
        mode: DispatchMode::Background,
        expected_effect: r#"element_exists(label="含税到手价")"#.to_owned(),
    };
    let dispatch_pb = to_pb_dispatch(&dispatch).ok_or("dispatch sample")?;
    let dispatch_row = row(
        "command_dispatch",
        iters,
        &dispatch,
        &dispatch_pb,
        |c| serde_json::to_vec(c).unwrap_or_default(),
        |b| {
            let _ = serde_json::from_slice::<CoreCommand>(b);
        },
        |p| {
            use prost::Message;
            let mut v = Vec::new();
            let _ = p.encode(&mut v);
            v
        },
        |b| {
            use prost::Message;
            let _ = pb::Dispatch::decode(b);
        },
    )?;
    Ok(vec![obs_row, intent_row, dispatch_row])
}
