#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
use fuyafastpath::*;
use serde_json::Value;

fn corpus() -> Value {
    let p = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../fixtures/corpus/zh_commands.json"
    );
    serde_json::from_str(&std::fs::read_to_string(p).unwrap()).unwrap()
}

fn base(c: &Value) -> Context {
    Context {
        apps: serde_json::from_value(c["apps"].clone()).unwrap(),
        ..Default::default()
    }
}

fn show(p: &Parse, unsettled: bool) -> String {
    let one = |c: &Command| match c {
        Command::OpenApp {
            app_id, settled, ..
        } => format!(
            "open:{app_id}{}",
            if unsettled && !settled { "?" } else { "" }
        ),
        Command::RemoveApp { app_id, .. } => format!("remove:{app_id}"),
        Command::QuitApp { app_id, .. } => format!("quit:{app_id}"),
        Command::OpenUrl { url } => format!("url:{url}"),
        Command::Search { query, app_id } => {
            format!("search:{}:{query}", app_id.clone().unwrap_or_default())
        }
        Command::Menu { command } => format!("menu:{command}"),
        Command::Scroll { direction, amount } => format!("scroll:{direction}:{amount}"),
        Command::TableRow { number, point } => format!("tableRow:{number}:{point}"),
        Command::AtRow {
            label,
            within,
            point,
        } => format!("row:{within}:{label}:{point}"),
        Command::Click { label } => format!("click:{label}"),
        Command::TypeText { text } => format!("type:{text}"),
        Command::Guide { mode } => format!("guide:{mode:?}"),
        Command::Pick { number } => format!("pick:{number}"),
        Command::Point { label } => format!("point:{label}"),
        Command::PressKey { key } => format!("key:{key}"),
        Command::RequestField { label } => format!("requestField:{label}"),
        Command::Fill { fields, .. } => format!("fill:{}", fields.len()),
        Command::MergeSheet { key, .. } => format!("merge:{}", key.as_deref().unwrap_or("?")),
        Command::ReportInputs { indices } => format!("reportInputs:{indices:?}"),
        Command::Quotes => "quotes".into(),
        Command::Todos => "todos".into(),
        Command::QuoteLens { lens } => {
            let mut s = format!(
                "lens:{}",
                serde_json::to_value(lens.sort).unwrap().as_str().unwrap()
            );
            if lens.descending {
                s += ":desc";
            }
            for i in &lens.only_items {
                s += &format!(":{i}");
            }
            for i in &lens.exclude {
                s += &format!(":-{i}");
            }
            s
        }
        Command::TodoLens { lens } => format!(
            "group:{}",
            serde_json::to_value(lens.group).unwrap().as_str().unwrap()
        ),
        Command::Fact { subject, value } => format!("fact:{subject}:{value}"),
        Command::Trash { .. } => "trash".into(),
        Command::Undo => "undo".into(),
        Command::Sketch { shape, .. } => format!("sketch {shape}"),
        Command::Restyle { .. } => "restyle".into(),
        Command::EraseSketch { .. } => "erase".into(),
        Command::Stop => "stop".into(),
    };
    p.commands.iter().map(one).collect::<Vec<_>>().join(" ")
}

fn check(cases: &Value, ctx: &Context, unsettled: bool) {
    let mut bad = vec![];
    for c in cases.as_array().unwrap() {
        let (t, want) = (c[0].as_str().unwrap(), c[1].as_str().unwrap());
        let p = parse(t, ctx);
        let got = show(&p, unsettled);
        if got != want || (!unsettled && !p.unresolved.is_empty()) {
            bad.push(format!(
                "{t}\n    want {want}\n    got  {got}  unresolved {:?}",
                p.unresolved
            ));
        }
    }
    assert!(bad.is_empty(), "\n{}", bad.join("\n"));
}

/// 陷阱句不得产生任何会被执行的完整结果。
fn traps(cases: &Value, ctx: &Context) {
    let mut bad = vec![];
    for t in cases.as_array().unwrap() {
        let t = t.as_str().unwrap();
        let p = parse(t, ctx);
        if p.unresolved.is_empty() || !p.commands.is_empty() {
            bad.push(format!("{t} → {} {:?}", show(&p, false), p.unresolved));
        }
    }
    assert!(bad.is_empty(), "\n{}", bad.join("\n"));
}

#[test]
fn commands_all_hit() {
    let c = corpus();
    check(&c["commands"], &base(&c), false);
}

#[test]
fn traps_all_fall_back() {
    let c = corpus();
    traps(&c["traps"], &base(&c));
}

#[test]
fn steering_with_context() {
    let c = corpus();
    let list = |k: &str| serde_json::from_value::<Vec<String>>(c["steer"][k].clone()).unwrap();
    let ctx = Context {
        quote_lens: Some(fuyaevidence::QuoteLens::default()),
        suppliers: list("suppliers"),
        items: list("items"),
        missing_shipping: list("missingShipping"),
        ..base(&c)
    };
    check(&c["steer"]["commands"], &ctx, false);
    traps(&c["steer"]["traps"], &ctx);
}

#[test]
fn speaking_prefix_only_settles_what_cannot_change() {
    let c = corpus();
    check(&c["partials"], &base(&c), true);
}

#[test]
fn follow_up_edits_the_chosen_apps() {
    let c = corpus();
    let ctx = Context {
        chosen: vec!["cal".into(), "notes".into()],
        ..base(&c)
    };
    assert_eq!(
        show(&parse("备忘录换成提醒事项", &ctx), false),
        "remove:notes open:rem"
    );
    assert_eq!(show(&parse("还有微信", &ctx), false), "open:wechat");
    assert_eq!(show(&parse("打开日历", &ctx), false), "");
}

#[test]
fn half_understood_sentence_says_so() {
    let c = corpus();
    let p = parse("打开日历和小本本", &base(&c));
    assert_eq!(show(&p, false), "open:cal");
    assert_eq!(p.unresolved, ["小本本"]);
}

#[test]
fn trash_must_be_an_affirmative_instruction_for_the_whole_set() {
    let ctx = Context {
        has_attachments: true,
        ..Default::default()
    };
    for prompt in [
        "这些文件不能删除",
        "这份合同先不要删除",
        "这些材料我没有删掉",
        "这些文件删除不了",
        "把这些文件移到废纸篓之前告诉我",
        "这三份报价都不许删掉",
        "这些文件别移到废纸篓",
        "这个按钮会删除附件",
        "这些文件可以删除吗？",
        "删除这份报价中重复的行",
        "删除这三个文件中较小的一个",
        "把这些文件移到废纸篓，然后打开邮件",
        "不要动，把这些文件移到废纸篓只是一个例子",
        "Don't move these files to the Trash",
        "Move these files to Trash?",
        "不要删除这份附件",
    ] {
        let p = parse(prompt, &ctx);
        assert!(!show(&p, false).contains("trash"), "{prompt}: {p:?}");
    }
}

#[test]
fn it_means_the_attachment_only_when_there_is_one() {
    let ctx = Context {
        has_attachments: true,
        ..Default::default()
    };
    for (request, count) in [
        ("把它移到废纸篓", Some(1)),
        ("把这个文件删掉", Some(1)),
        ("把它们移到废纸篓", None),
        ("删除这些附件", None),
    ] {
        let p = parse(request, &ctx);
        assert_eq!(p.commands, vec![Command::Trash { count }], "{request}");
        assert!(p.unresolved.is_empty());
        let p = parse(request, &Context::default());
        assert!(
            !p.commands
                .iter()
                .any(|c| matches!(c, Command::Trash { .. })),
            "{request}"
        );
    }
}

#[test]
fn counted_trash_preserves_the_requested_size() {
    for (request, count) in [
        ("删除这三份报价", Some(3)),
        ("把这两份资料移到废纸篓", Some(2)),
        ("把这12个文件移入废纸篓", Some(12)),
        ("请把这些文件移到废纸篓。", None),
        ("Move these files to the Trash.", None),
    ] {
        let p = parse(request, &Context::default());
        assert_eq!(p.commands, vec![Command::Trash { count }], "{request}");
        assert!(p.unresolved.is_empty());
    }
}
