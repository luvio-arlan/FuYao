//! Contrast pairs use different labels and values from the phrasing probe.
//! A parsing hit must preserve authorization, destination and every byte.
use fuyafastpath::{Command, Context, Scope, resolve};
use serde_json::json;

fn one(line: &str, name: &str, expected: &str) {
    let turn = resolve(line, &Context::default(), Scope::Auto);
    assert_eq!(turn.scope, Scope::Form, "{line} -> {turn:?}");
    assert!(turn.parsed.unresolved.is_empty(), "{line}");
    assert_eq!(
        json!(turn.parsed.commands),
        json!([{"kind":"fill","fields":[{"label":name,"text":expected}],"sheet":false}]),
        "{line}"
    );
    let raw = json!(turn);
    assert_eq!(raw["form"]["action"], "fill", "{line}");
    assert_eq!(raw["form"]["allowSubmit"], false, "{line}");
    let source = &raw["form"]["values"][0];
    let span = source["start"].as_u64().zip(source["end"].as_u64());
    assert_eq!(
        span.and_then(|(a, b)| line.get(a as usize..b as usize)),
        Some(expected),
        "{line}"
    );
}

#[test]
fn assign_only_explicit_values_and_expose_their_original_utf8_location() {
    for (line, label, value) in [
        (
            "  扶摇，麻烦把学号改成「0098X」，暂时不要提交。  ",
            "学号",
            "0098X",
        ),
        ("把‘别提交’写进备注", "备注", "别提交"),
        (
            "把「先不要帮我填，别保存」写到备注里，先别发出去。",
            "备注",
            "先不要帮我填，别保存",
        ),
        ("备注写“  Ma\u{301}ria。  ”。", "备注", "  Ma\u{301}ria。  "),
        ("员工编号这栏帮我写个 0312，别提交。", "员工编号", "0312"),
        ("学号就填 00075 吧，不要提交。", "学号", "00075"),
        ("邮编填入00678吧", "邮编", "00678"),
        ("00714 是邮编，填一下，别提交。", "邮编", "00714"),
        ("我的公司是梅溪，帮我写上去。", "公司", "梅溪"),
        (
            "在计算机科学这个部门，帮忙填一下部门。",
            "部门",
            "计算机科学",
        ),
        ("请录入姓名「赵  斐」。", "姓名", "赵  斐"),
        ("城市这一格填上「上海」吧。", "城市", "上海"),
        ("公司填写「网吧」。", "公司", "网吧"),
        (
            "邮箱填入 Lin.Dev+5@example.org，暂不提交。",
            "邮箱",
            "Lin.Dev+5@example.org",
        ),
    ] {
        one(line, label, value);
    }
}

#[test]
fn negation_cannot_license_mutation_even_through_model_fallback() {
    for line in [
        "不要帮我填",
        "不要帮我填工号",
        "请不要把工号填入 321",
        "先别帮我填写工号，再保存草稿",
        "只指给我看",
        "只指给我看，工号填入 00042",
        "不许帮我改部门",
        "我不想填了",
        "请不要代我填写地址。",
        "不用帮我录入部门「法务」。",
        "先别交。",
        "我自己填，别动",
        "不要提交，工号填入00042，再提交",
        "工号别填 0007，填 0008",
        "别点保存草稿，也别提交",
        "不要帮我存草稿。",
        "不要把‘同意’写进备注。",
        "先不要填，部门写「销售」。",
        "请只告诉我怎么填。",
        "保存草稿在哪里，别替我点。",
        "先别提交，点一下「提交」。",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            matches!(t.scope, Scope::Guide | Scope::Ask),
            "{line} -> {t:?}"
        );
        assert!(
            t.parsed
                .commands
                .iter()
                .all(|c| matches!(c, Command::Point { .. })),
            "{line}"
        );
    }
}

#[test]
fn qualify_draft_without_granting_a_generic_button_press() {
    for line in [
        "先存成草稿，暂时不要提交。",
        "帮忙点下保存草稿，不要提交。",
        "先别提交，帮我把这张表存到草稿。",
        "把表单存为草稿就好，别交。",
        "这张申请先别交，点一下「保存草稿」。",
        "先不要发出去；麻烦把这份申请保存为草稿。",
        "Save as a draft without publishing.",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        let raw = json!(t);
        assert_eq!(raw["form"]["action"], "saveDraft", "{line} -> {t:?}");
        assert_eq!(raw["form"]["allowSubmit"], false);
        assert!(t.parsed.unresolved.is_empty());
        assert_eq!(t.parsed.commands.len(), 1);
    }
}

#[test]
fn uncertain_unsourced_or_compound_text_never_becomes_a_partial_write() {
    for line in [
        "请录入公司「下周再说",
        "部门填入未知",
        "工号填入不知道",
        "工号填入上次那个",
        "工号填入001还是002",
        "工号填入 0001，部门填入待定。",
        "写一篇作文，先不要提交",
        "工号填入 010 然后提交",
        "请在备注里写一封邮件，先不要提交。",
        "我的部门是统计，帮忙填一下公司。",
        "我的工号是 0042",
        "城市填「杭州」或者「嘉兴」。",
        "部门填入「设计」之后再点提交",
        "先把这张表存成草稿并发送，别提交。",
        "请问把「先别交」写进备注要怎么操作？",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            t.parsed
                .commands
                .iter()
                .all(|c| matches!(c, Command::Point { .. } | Command::RequestField { .. })),
            "{line} -> {t:?}"
        );
    }
}

#[test]
fn slot_substitution_does_not_depend_on_one_name_or_value() {
    for label in ["所在城市", "员工号", "邮箱", "姓名", "部门", "邮编"] {
        for value in ["00317", "HéLLo-2", "明天再填", "别提交", "A，，B"] {
            one(
                &format!("请把「{value}」写进{label}，不要提交。"),
                label,
                value,
            );
        }
    }
}

#[test]
fn ambiguous_values_or_denied_edits_do_not_fall_back_to_unrestricted_control() {
    for line in [
        "请别修改工号",
        "别帮我编辑备注",
        "不要为我录入姓名",
        "暂时不填写工号",
        "禁止代填姓名",
        "只讲一下怎么填，别替我写",
        "部门填入未知",
        "工号填入待定",
        "我的工号是007",
        "部门填入姓名还是工号",
        "我的部门是统计，帮忙填一下公司。",
        "工号填入「007」，邮编填入007",
        "工号填写00123，然后点提交，别交",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            matches!(t.scope, Scope::Ask | Scope::Guide) || json!(t)["form"]["action"] == "preview",
            "{line} -> {t:?}"
        );
        assert!(t.parsed.commands.is_empty(), "{line} -> {t:?}");
    }
}

#[test]
fn field_binding_never_confuses_attachments_or_quoted_restrictions() {
    let ctx = Context {
        has_attachments: true,
        tables: vec!["Template.xlsx".to_owned()],
        ..Context::default()
    };
    let t = resolve("把「00123」写进工号，先不提交。", &ctx, Scope::Auto);
    assert!(t.parsed.commands.is_empty(), "{t:?}");
    for line in ["把‘别提交’写进备注", "把「先不要填」写进备注"] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(json!(t)["form"]["explicitLimit"], false);
    }
}

#[test]
fn fields_and_save_share_one_bounded_draft_with_no_submit() {
    for line in [
        "工号填 00042，部门填研发，存个草稿，别交",
        "工号填入「00042」，部门填入研发，存为草稿",
        "请先不要提交，工号填入00042，部门填研发，存成草稿。",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        let v = json!(t);
        assert_eq!(v["form"]["action"], "saveDraft", "{line} {t:?}");
        assert_eq!(v["form"]["allowSubmit"], false);
        assert_eq!(v["form"]["values"].as_array().map(Vec::len), Some(2));
        assert_eq!(
            json!(t.parsed.commands),
            json!([{"kind":"fill","fields":[{"label":"工号","text":"00042"},{"label":"部门","text":"研发"}],"sheet":false},
                {"kind":"click","label":"保存草稿"}])
        );
    }
}

#[test]
fn draft_never_executes_a_subset_or_consumes_quoted_instructions() {
    one(
        "备注填入「工号填 00042，存个草稿」，别交",
        "备注",
        "工号填 00042，存个草稿",
    );
    for line in [
        "工号填入00042，部门随便，存个草稿，别交",
        "工号填入00042，提交，存个草稿，别交",
        "工号填入00042，别存草稿",
        "工号填入00042，存草稿后再发送，别交",
        "工号填入00042，先别写部门，存个草稿，别交",
        "工号填入00042，存成草稿，存个草稿，别交",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        let v = json!(t);
        assert_eq!(v["form"]["action"], "preview", "{line} {t:?}");
        assert!(t.parsed.commands.is_empty(), "{line} {t:?}");
    }
}

#[test]
fn concise_draft_requests_stay_local_without_changing_titled_model_control() {
    for line in [
        "保存草稿",
        "只存草稿",
        "先存成草稿",
        "存个草稿",
        "存一份草稿",
        "Save draft",
        "Save as a draft.",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(json!(t)["form"]["action"], "saveDraft", "{t:?}");
        assert_eq!(t.parsed.commands.len(), 1);
    }
    for line in [
        "在留言板里以北岸为题存一份草稿",
        "Save a draft titled River",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(t.parsed.commands.is_empty(), "{t:?}");
        assert_eq!(t.scope, Scope::Auto);
    }
}

#[test]
fn neither_auxiliary_verbs_nor_implicit_file_scope_can_expand_a_draft() {
    for line in [
        "不要去保存或提交",
        "请别擅自改动部门",
        "工号登记0001，部门写研发，不要去保存或提交",
        "填写工号1111，但不要尝试保存",
        "只指给我看，存一份草稿",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(json!(t)["form"]["action"], "preview", "{t:?}");
    }
    let files = Context {
        has_attachments: true,
        ..Context::default()
    };
    for line in ["保存草稿，别提交", "标题填入123，存成草稿，别交"] {
        let t = resolve(line, &files, Scope::Auto);
        assert!(t.parsed.commands.is_empty(), "{t:?}");
    }
}

#[test]
fn an_unfinished_qualification_cannot_be_stripped_to_authorize_saving() {
    for line in [
        "工号填00042，保存草稿，但",
        "工号填00042，保存草稿，但是",
        "工号填00042，保存草稿，",
        "保存草稿 but",
        "保存草稿 and",
        "部门填研发，存个草稿；",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(json!(t)["form"]["action"], "preview", "{t:?}");
        assert!(t.parsed.commands.is_empty());
    }
}
