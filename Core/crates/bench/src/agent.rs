//! 智能体内核的耗时与省下的字数：大界面的整理与差量、协议解码、脱敏、本机做法检索。

use std::time::Instant;

use fuyaagent::{Decoder, Dialect, Habits, Look, Move, Profile, Raw, Scene, Snapshot, Veil};
use serde_json::{Value, json};

fn screen(n: usize, changed: usize) -> Snapshot {
    let mut elements = vec![Raw {
        role: "AXWindow".into(),
        label: "收件箱".into(),
        enabled: true,
        shown: true,
        ..Raw::default()
    }];
    for i in 1..n {
        let row = i % 4 == 0;
        elements.push(Raw {
            role: ["AXRow", "AXStaticText", "AXButton", "AXStaticText"][i % 4].into(),
            label: if i < changed {
                format!("刚刚更新的第 {i} 项")
            } else {
                format!("第 {i} 项 报价与交期说明")
            },
            enabled: true,
            press: i % 2 == 0,
            shown: i < 400,
            parent: Some(if row { 0 } else { i - i % 4 }),
            ..Raw::default()
        });
    }
    Snapshot {
        app: "邮件".into(),
        window: "收件箱".into(),
        elements,
        partial: false,
    }
}

/// 跑 `n` 次，取中位数，单位微秒。
fn median(n: usize, mut f: impl FnMut()) -> f64 {
    let mut t: Vec<f64> = (0..n)
        .map(|_| {
            let at = Instant::now();
            f();
            at.elapsed().as_secs_f64() * 1e6
        })
        .collect();
    t.sort_by(f64::total_cmp);
    t.get(n / 2).copied().unwrap_or_default()
}

pub fn run(elements: usize) -> Result<Value, String> {
    let full = screen(elements, 0);
    let first = median(50, || {
        let mut s = Scene::default();
        s.update(&full);
        std::hint::black_box(s.tell("找到报价", 1800));
    });

    // 一次十二轮的任务，每轮变动几项。
    let mut s = Scene::default();
    let (mut sent, mut whole) = (0, 0);
    for round in 0..12 {
        s.update(&screen(elements.min(400), round * 3));
        let (_, cost) = s.tell("找到报价", 100_000);
        sent += cost.sent;
        whole += cost.full;
    }
    let mut k = 0;
    let again = median(50, || {
        k += 1;
        s.update(&screen(elements, k % 7));
        std::hint::black_box(s.tell("找到报价", 1800));
    });

    let profile = Profile {
        id: "b".into(),
        dialect: Dialect::Chat,
        base_url: "http://localhost:1/v1".into(),
        model: "m".into(),
        vision: false,
        effort: None,
        plan: false,
    };
    let reply: String = (0..20_000)
        .map(|_| {
            format!(
                "data: {}\n\n",
                json!({"choices": [{"delta": {"content": "扶摇"}}]})
            )
        })
        .collect();
    let decode = median(10, || {
        let mut d = Decoder::new(&profile);
        for c in reply.as_bytes().chunks(1400) {
            std::hint::black_box(d.push(c));
        }
    });

    let text =
        "联系人 13812345678，邮箱 a@b.com。这一段是普通的正文内容，没有别的信息。".repeat(200);
    let veil = median(50, || {
        std::hint::black_box(Veil::default().hide(&text));
    });

    let mut habits = Habits::default();
    for i in 0..200 {
        habits.learn(
            &format!("在第{i}个项目里查一下王小明的进度"),
            &[Move {
                verb: "click".into(),
                look: Some(Look {
                    role: "AXRow".into(),
                    label: "王小明".into(),
                    within: String::new(),
                }),
                params: [("n".to_owned(), i.to_string())].into(),
            }],
        );
    }
    let recall = median(200, || {
        std::hint::black_box(habits.recall("在第199个项目里查一下李雷的进度", &[]));
    });
    if habits
        .recall("在第199个项目里查一下李雷的进度", &[])
        .is_none()
    {
        return Err("学会的做法没有被想起来".into());
    }

    #[allow(clippy::cast_precision_loss)]
    let saved = 100.0 * (1.0 - sent as f64 / whole as f64);
    #[allow(clippy::cast_precision_loss)]
    let speed = reply.len() as f64 / decode;
    Ok(json!({
        "elements": elements,
        "first_look_us": first.round(),
        "next_look_us": again.round(),
        "delta_saved_percent": (saved * 10.0).round() / 10.0,
        "decode_mb_per_s": speed.round(),
        "veil_us": veil.round(),
        "veil_chars": text.chars().count(),
        "habits": habits.list().len(),
        "recall_us": (recall * 10.0).round() / 10.0,
    }))
}
