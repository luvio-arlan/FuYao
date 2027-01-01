use fuyafastpath::{Context, Scope, resolve};
use serde_json::json;

#[test]
fn names_a_control_and_its_group_separately() {
    for (line, within, label, point) in [
        (
            "Click Preview in the Project 71 row.",
            "Project 71",
            "Preview",
            false,
        ),
        (
            "Point to the Download button for Alex.",
            "Alex",
            "Download",
            true,
        ),
        (
            "Please preview Invoice 009, not Invoice 90.",
            "Invoice 009",
            "Preview",
            false,
        ),
        (
            "Please click the Export button in row Chemistry.",
            "Chemistry",
            "Export",
            false,
        ),
        ("请点周宁那一行的查看材料。", "周宁", "查看材料", false),
        ("请标出「李华」这一行的下载按钮。", "李华", "下载", true),
        ("点击张三的导出按钮。", "张三", "导出", false),
        ("给我指出项目 7 那一行的展开按钮。", "项目 7", "展开", true),
        (
            "Show me where to click Preview in row Delta.",
            "Delta",
            "Preview",
            true,
        ),
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(
            t.scope,
            if point { Scope::Guide } else { Scope::Auto },
            "{line}"
        );
        assert_eq!(
            json!(t.parsed.commands),
            json!([{"kind":"atRow","label":label,"within":within,"point":point}]),
            "{line}: {t:?}"
        );
        assert!(t.parsed.unresolved.is_empty());
    }
}

#[test]
fn a_qualifier_is_never_silently_dropped() {
    for line in [
        "Click Preview for Olivia and then send.",
        "Click Preview for Olivia or Oliver.",
        "Click Preview for her.",
        "Don't click Export for Olivia.",
        "Preview ID 47, not ID 47.",
        "Preview ID 47, not ID 48 and delete it.",
        "Preview this file.",
        "点击这位同学的导出按钮。",
        "不要点击张三的导出按钮。",
        "点张三或李四那一行的下载。",
        "点张三那一行的下载，然后发送。",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            !json!(t.parsed.commands)
                .as_array()
                .into_iter()
                .flatten()
                .any(|c| c["kind"] == "atRow" && c["point"] == false),
            "{line}: {t:?}"
        );
    }
}

#[test]
fn an_indexed_row_is_never_a_badge_or_an_edit() {
    for (line, number, point) in [
        ("选中第二行。", 2, false),
        ("请点一下第 31 行", 31, false),
        ("选择第一百零三行", 103, false),
        ("Select the second row", 2, false),
        ("Select row 171", 171, false),
        ("点击第11行", 11, false),
        ("指出第二行", 2, true),
        ("请标出第一行", 1, true),
        ("第3行在哪里？", 3, true),
        ("Where is row 3?", 3, true),
        ("Highlight the third row", 3, true),
        ("Point to row 12.", 12, true),
        ("Show me where to click row 4.", 4, true),
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(
            t.scope,
            if point { Scope::Guide } else { Scope::Auto },
            "{line}"
        );
        assert_eq!(
            json!(t.parsed.commands),
            json!([{"kind":"tableRow","number":number,"point":point}]),
            "{line} {t:?}"
        );
    }
    for line in [
        "不要选中第二行",
        "选择第零行",
        "点第 -2 行",
        "指给我看不要点第2行",
        "输入选择第2行",
        "选中第2行然后发出",
        "选中第2行的删除按钮",
        "Click row 2?",
        "select row 2 and submit",
        "select rows 2-6",
        "show me how to select row 2 then send",
        "do not click row 1",
        "type select row 2",
        "select the 2nd and 3rd row",
        "Select row 0",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, fuyafastpath::Command::TableRow { point: false, .. })),
            "{line} {t:?}"
        );
    }
}
