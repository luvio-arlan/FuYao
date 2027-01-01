//! Spoken continuations. The final sentence controls the whole turn.
use fuyaevidence::SortKey;
use fuyafastpath::{AppName, Command, Context, Guide, Scope, resolve};

fn context() -> Context {
    Context {
        apps: ["星图", "便笺", "Calendar", "Notes"]
            .map(|name| AppName {
                id: name.into(),
                names: vec![name.into()],
            })
            .to_vec(),
        has_attachments: true,
        documents: vec!["A.csv".into(), "B.csv".into()],
        ..Default::default()
    }
}

#[test]
fn unfinished_correction_never_launches_the_prefix() {
    for s in [
        "打开星图和便笺，不对，别开",
        "打开星图和便笺算了都不要打开",
        "Open Calendar and Notes, actually don't open them.",
        "Open Calendar, no, never mind",
        "Open Calendar and Notes. Cancel that.",
    ] {
        let t = resolve(s, &context(), Scope::Auto);
        assert_eq!(t.parsed.commands, [Command::Stop], "{s} {t:?}");
        assert!(t.parsed.unresolved.is_empty());
    }
    for s in ["输入打开星图不对别开", "Type open Calendar, no, never mind"] {
        assert!(
            matches!(
                &resolve(s, &context(), Scope::Auto).parsed.commands[..],
                [Command::TypeText { .. }]
            ),
            "{s}"
        );
    }
}

#[test]
fn repair_is_limited_to_switching_the_overlay() {
    for s in [
        "显示编号不对改成显示输入框",
        "显示编号，算了，显示输入框。",
        "Show numbers, no, show fields instead.",
        "Show numbers no Show fields instead",
    ] {
        assert_eq!(
            resolve(s, &context(), Scope::Auto).parsed.commands,
            [Command::Guide {
                mode: Guide::Fields
            }],
            "{s}"
        );
    }
    for s in [
        "不要显示编号不对改成显示输入框",
        "Show numbers no show fields instead and click Send",
        "Type show numbers no show fields instead",
    ] {
        assert_ne!(
            resolve(s, &context(), Scope::Auto).parsed.commands,
            [Command::Guide {
                mode: Guide::Fields
            }],
            "{s}"
        );
    }
}

#[test]
fn total_including_delivery_and_tax_is_not_shipping_alone() {
    let mut ctx = context();
    for s in [
        "比较这两个文件里面的报价告诉我哪家供应商的含税价格加上运费以后最便宜",
        "比较这两份文件的报价，按含税到手价排。",
        "Compare the prices in both files and tell me which supplier has the lowest total cost, including delivery and tax.",
        "Compare quotes from both files by total including tax and shipping",
    ] {
        let t = resolve(s, &ctx, Scope::Auto);
        assert!(
            matches!(&t.parsed.commands[..],[Command::ReportInputs{indices},Command::Quotes,Command::QuoteLens{lens}] if indices==&[0,1] && lens.sort==SortKey::Landed && !lens.descending),
            "{s} {t:?}"
        );
        let mut three = context();
        three.documents.push("Private.csv".into());
        let blocked = resolve(s, &three, Scope::Auto);
        assert_eq!(
            blocked.parsed.commands,
            [Command::ReportInputs { indices: vec![] }],
            "{s} {blocked:?}"
        );
    }
    ctx.documents.push("C.csv".into());
    for s in [
        "Compare all quotes",
        "Compare the quotes in all files",
        "比较所有附件的报价",
        "对比全部报价",
        "Extract tasks from all files",
        "从所有附件提取待办",
    ] {
        let t = resolve(s, &ctx, Scope::Auto);
        assert!(
            matches!(&t.parsed.commands[..],[Command::ReportInputs{indices},Command::Quotes|Command::Todos,..] if indices==&[0,1,2]),
            "{s} {t:?}"
        );
    }
    for s in [
        "Compare all quotes excluding C.csv",
        "Compare both quotes and delete them",
        "比较所有附件的报价但排除 C.csv",
        "从所有附件提取待办并发邮件",
    ] {
        let t = resolve(s, &ctx, Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Quotes | Command::Todos)),
            "{s} {t:?}"
        );
    }
}

#[test]
fn natural_form_conjunctions_do_not_swallow_the_next_value() -> Result<(), String> {
    for (s, names, values) in [
        (
            "Set Name to Jamie and City to London, but do not submit.",
            ["Name", "City"],
            ["Jamie", "London"],
        ),
        (
            "Fill in name with Jane and city with New York without submitting.",
            ["name", "city"],
            ["Jane", "New York"],
        ),
        (
            "姓名填入李明城市填入伦敦先不要提交",
            ["姓名", "城市"],
            ["李明", "伦敦"],
        ),
        (
            "把姓名填成王芳再把所在城市填成上海先别提交",
            ["姓名", "所在城市"],
            ["王芳", "上海"],
        ),
        (
            "姓名填写陈立工号填写00042",
            ["姓名", "工号"],
            ["陈立", "00042"],
        ),
    ] {
        let t = resolve(s, &Context::default(), Scope::Auto);
        let [Command::Fill { fields, .. }] = &t.parsed.commands[..] else {
            return Err(format!("{s} {t:?}"));
        };
        assert_eq!(
            fields.iter().map(|f| f.label.as_str()).collect::<Vec<_>>(),
            names,
            "{s}"
        );
        assert_eq!(
            fields.iter().map(|f| f.text.as_str()).collect::<Vec<_>>(),
            values,
            "{s}"
        );
    }
    for s in [
        "Set Department to “Arts and Sciences”",
        "Set Department to Arts and Sciences",
        "备注填入「姓名填入李明城市填入上海」",
    ] {
        assert!(
            matches!(&resolve(s,&Context::default(),Scope::Auto).parsed.commands[..],[Command::Fill{fields,..}] if fields.len()==1),
            "{s}"
        );
    }
    Ok(())
}

#[test]
fn a_misheard_verb_is_only_a_local_suggestion_with_no_action_authority() {
    use fuyafastpath::voice_draft;
    for s in [
        "姓名田入李明城市田入伦敦先不要提交",
        "Said name to Jamie and city to London, but do not submit.",
        "Send name to Jamie and city to London, but Do not submit",
    ] {
        let fields = voice_draft(s);
        assert_eq!(fields.len(), 2, "{s}");
        assert!(matches!(fields[0].text.as_str(), "Jamie" | "李明"));
        assert!(matches!(fields[1].text.as_str(), "London" | "伦敦"));
        assert!(
            !resolve(s, &Context::default(), Scope::Auto)
                .parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Fill { .. }))
        );
    }
    for s in [
        "Send name to Jamie",
        "Send this to London, but do not submit",
        "Send Email to Jamie and click Save, but do not submit",
        "输入姓名田入李明先不要提交",
        "姓名田入李明并提交",
        "姓名田入李明城市田入伦敦",
        "姓名田入张三邮箱田入「确认」先不要提交",
        "Type Send name to Jamie and city to London, but do not submit",
        "姓名填入山田入江先不要提交",
        "姓名田入张三不要把城市填入北京先不要提交",
        "田入显示编号别提交",
        "姓名田入确认执行先不要提交",
    ] {
        assert!(voice_draft(s).is_empty(), "{s}");
    }
}
