use fuyafastpath::{Command, Context, Scope, resolve};
use serde_json::{Value, json};

fn command(input: &str) -> (Scope, Value) {
    let t = resolve(input, &Context::default(), Scope::Auto);
    (t.scope, json!(t.parsed.commands))
}

#[test]
fn missing_facts_are_local_questions_with_no_payload() {
    for (line, label) in [
        ("请把我的邮编也顺便填上。", "邮编"),
        ("帮我把学号填好", "学号"),
        ("填写邮箱，不要提交。", "邮箱"),
        ("把工作地点这一栏补上。", "工作地点"),
        ("Could you fill in my email address?", "email address"),
        ("Please fill in the Floor field.", "Floor"),
        (
            "Fill in my staff number without submitting.",
            "staff number",
        ),
    ] {
        assert_eq!(
            command(line),
            (Scope::Form, json!([{"kind":"requestField","label":label}])),
            "{line}"
        );
    }
    for line in [
        "指导我填写邮箱",
        "请问如何填写我的学号",
        "不要把我的编号填上",
        "我自己填写邮箱",
        "只填写附件",
        "填好后提交",
        "把这个表格填好",
        "填写邮箱并发送",
        "填写姓名和邮箱",
        "把A1填上。",
        "fill in my application",
        "Fill in the form",
        "Fill in the attached file",
        "Tell me how to fill in the Floor field.",
        "Fill in my email and submit.",
        "Fill in the blanks.",
        "Fill the spreadsheet.",
        "Fill in the postal code from this document.",
    ] {
        let (_, actions) = command(line);
        assert!(
            !actions
                .as_array()
                .into_iter()
                .flatten()
                .any(|v| v["kind"] == "requestField"),
            "{line}: {actions}"
        );
    }
}

#[test]
fn sentence_punctuation_is_outside_a_field_value_but_quotes_preserve_it() {
    for (line, label, text) in [
        ("把标题填上「下雨了！」。", "标题", "下雨了！"),
        ("帮我把「人文与艺术」填到部门那一栏。", "部门", "人文与艺术"),
        ("把「甲。乙」写到备注里。", "备注", "甲。乙"),
        ("姓名填入陈  川。", "姓名", "陈  川"),
        ("把学号一栏填成 000051。", "学号", "000051"),
        ("Fill Name with O’Neill.", "Name", "O’Neill"),
        (
            "Fill Display name with “  Jo.  ”.",
            "Display name",
            "  Jo.  ",
        ),
        (
            "邮箱填入name+lab@uni.example。",
            "邮箱",
            "name+lab@uni.example",
        ),
        ("备注填写「。」。", "备注", "。"),
        ("Fill Balance with 00.50.", "Balance", "00.50"),
    ] {
        let (_, actions) = command(line);
        assert_eq!(
            actions,
            json!([{"kind":"fill","sheet":false,"fields":[{"label":label,"text":text}]}]),
            "{line}"
        );
    }
    for line in [
        "请把我的邮编填上。",
        "工号填入！",
        "姓名填上...",
        "把学号填上「未知。",
        "Fill ID with .",
        "请把邮箱填上然后发出去。",
        "Fill Name with that.",
        "把姓名填上那个。",
        "填入标题和内容",
        "Name 写一篇作文",
        "写一篇作文，先不要提交。",
        "Name填上收件人，并发送。",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Fill { .. })),
            "{line} -> {t:?}"
        );
    }
}

#[test]
fn affirmative_fields_with_draft_ceiling_are_a_single_plan() {
    for (line, want) in [
        (
            "出生地写西安，所在城市写成都，先别提交。",
            vec![("出生地", "西安"), ("所在城市", "成都")],
        ),
        (
            "Please put r.soto+lab@example.org in Email without submitting.",
            vec![("Email", "r.soto+lab@example.org")],
        ),
        (
            "Put “Design in Q2, Arts and Craft” in Event title. Leave the form open.",
            vec![("Event title", "Design in Q2, Arts and Craft")],
        ),
        (
            "Enter 09:05 as the start time. Leave the form open.",
            vec![("start time", "09:05")],
        ),
        (
            "Please enter Su as my last name and Iris as my first name. Don't submit.",
            vec![("last name", "Su"), ("first name", "Iris")],
        ),
        (
            "Set Department to “Arts and Sciences” and leave the form open.",
            vec![("Department", "Arts and Sciences")],
        ),
        (
            "把「王  梅」填到姓名那一栏，先不要提交。",
            vec![("姓名", "王  梅")],
        ),
        (
            "Put “Research and Development” in Department and then 07 in Staff number. Don't submit.",
            vec![
                ("Department", "Research and Development"),
                ("Staff number", "07"),
            ],
        ),
    ] {
        let (scope, actions) = command(line);
        let fields: Vec<_> = want
            .iter()
            .map(|(field, value)| json!({"label":field,"text":value}))
            .collect();
        assert_eq!(
            (scope, actions),
            (
                Scope::Form,
                json!([{"kind":"fill","sheet":false,"fields":fields}])
            ),
            "{line}"
        );
    }
    assert_eq!(
        command("Save as a draft without publishing.").1,
        json!([{"kind":"click","label":"Save draft"}])
    );
    for line in [
        "Put Mark in Full name and press Save. Don't submit.",
        "Put it in Department without submitting.",
        "Put that in Email without submitting.",
        "Put someone in charge of the room. Leave the form open.",
        "Set Name to Jo then press Enter.",
        "Fill City with Osaka. Press Send.",
        "Enter my email in the form. Do not submit it.",
        "Put Maria in Department with apologies.",
        "Set alarm to 7.",
        "Set brightness to 50.",
        "Enter the building in ten minutes.",
        "Set a timer to 2.",
        "Set up a meeting in Room.",
        "先别把姓名写在这，先别提交。",
        "请在备注里写一封邮件，先不要提交。",
        "我自己填，先不要提交",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Fill { .. } | Command::Click { .. })),
            "{line} -> {t:?}"
        );
    }
}

#[test]
fn a_fact_is_data_only_until_the_user_asks_to_enter_it() {
    for (line, label, value) in [
        (
            "My last name is O’Neill. Add that to the application.",
            "last name",
            "O’Neill",
        ),
        (
            "My full name is Ana María Gómez. Please fill that in for me.",
            "full name",
            "Ana María Gómez",
        ),
        (
            "Staff number is 00A-127. Enter it exactly.",
            "Staff number",
            "00A-127",
        ),
        (
            "我的工号是 00402，请帮我填上。先不要提交。",
            "工号",
            "00402",
        ),
        ("我叫小李，帮我填上。", "姓名", "小李"),
        (
            "My department is “Health, Law and Society”. Please put it in the form.",
            "department",
            "Health, Law and Society",
        ),
    ] {
        assert_eq!(
            command(line),
            (
                Scope::Form,
                json!([{"kind":"fill","sheet":false,"fields":[{"label":label,"text":value}]}])
            ),
            "{line}"
        );
    }
    for line in [
        "My last name is O'Leary.",
        "My first name is Jules. Don't enter it.",
        "My phone is broken. Enter it exactly.",
        "My employee ID is missing. Enter it exactly.",
        "My name is Anna. Change it to Alicia.",
        "我的工号是 007，千万别填上。",
        "手机号是多少，请帮我填上。",
        "我叫张三，请不要提交。",
        "请不要把旧姓名当成新姓名。",
        "They said my name is 11. Enter it exactly.",
        "My last name is Jones. Instead enter it in First name.",
        "Department is this one. Enter it exactly.",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Fill { .. })),
            "{line}: {t:?}"
        );
    }
}

#[test]
fn field_values_keep_the_first_character_of_adjacent_words() {
    for (line, values) in [
        (
            "先在标题填清风，再在城市填杭州，不要提交。",
            vec![("标题", "清风"), ("城市", "杭州")],
        ),
        (
            "先在标题里填「清风」，再把城市写成杭州，别发送。",
            vec![("标题", "清风"), ("城市", "杭州")],
        ),
        (
            "先在姓名一栏填写李四，地址填上海市徐汇区",
            vec![("姓名", "李四"), ("地址", "上海市徐汇区")],
        ),
        (
            "姓名填上官明，城市填成都。",
            vec![("姓名", "上官明"), ("城市", "成都")],
        ),
        ("地址填上海", vec![("地址", "上海")]),
        ("城市写成都", vec![("城市", "成都")]),
        ("姓名填成龙", vec![("姓名", "成龙")]),
        ("名字填为民", vec![("名字", "为民")]),
        ("把标题填上周总结", vec![("标题", "上周总结")]),
        (
            "把城市填上「海口」，把姓名填成「龙」。",
            vec![("城市", "海口"), ("姓名", "龙")],
        ),
        (
            "把姓名填上 李华，地址填成都高新区",
            vec![("姓名", "李华"), ("地址", "成都高新区")],
        ),
        (
            "姓名输入框填入苏青，城市输入框填入上海",
            vec![("姓名", "苏青"), ("城市", "上海")],
        ),
    ] {
        let fields = values
            .iter()
            .map(|(k, v)| json!({"label":k,"text":v}))
            .collect::<Vec<_>>();
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(t.parsed.unresolved.is_empty(), "{line} -> {t:?}");
        assert_eq!(
            json!(t.parsed.commands),
            json!([{"kind":"fill","sheet":false,"fields":fields}]),
            "{line}"
        );
    }
}

#[test]
fn an_explicit_submit_limit_cannot_be_swallowed_by_a_value() {
    for (line, fields) in [
        (
            "在姓名栏输入张三，在城市栏输入上海，先不提交。",
            vec![("姓名", "张三"), ("城市", "上海")],
        ),
        (
            "在姓名填田浩，在地址填上海市徐汇区，不用发。",
            vec![("姓名", "田浩"), ("地址", "上海市徐汇区")],
        ),
        (
            "请把部门写成编辑部，不要点击提交。",
            vec![("部门", "编辑部")],
        ),
        (
            "先别提交，姓名填入上官明，城市填入成都。",
            vec![("姓名", "上官明"), ("城市", "成都")],
        ),
        (
            "Please enter Lee for First name then Wu for Last name. Do not click Submit.",
            vec![("First name", "Lee"), ("Last name", "Wu")],
        ),
        (
            "Don't submit this form. Enter 007 in the student number field, and North Hall for location.",
            vec![("student number", "007"), ("location", "North Hall")],
        ),
    ] {
        let fields = fields
            .iter()
            .map(|(k, v)| json!({"label":k,"text":v}))
            .collect::<Vec<_>>();
        assert_eq!(
            command(line),
            (
                Scope::Form,
                json!([{"kind":"fill","sheet":false,"fields":fields}])
            ),
            "{line}"
        );
    }

    for line in [
        "别点提交",
        "不要发出去",
        "别点“提交”，只是告诉我它在哪。",
        "姓名填入张三，别填写城市",
        "别输入任何文字，也别点击提交。",
        "先别填姓名，之后再点提交",
        "请勿点击下一步",
        "不要保存更改",
        "Don't enter a name or click Send.",
        "Do not fill any fields. Click nothing.",
        "Do not send. Don't put London in City.",
    ] {
        let turn = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            matches!(turn.scope, Scope::Guide | Scope::Ask),
            "{line} => {turn:?}"
        );
        assert!(
            turn.parsed
                .commands
                .iter()
                .all(|c| matches!(c, Command::Point { .. })),
            "{line}"
        );
    }
}
