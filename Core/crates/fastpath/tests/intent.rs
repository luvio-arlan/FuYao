//! Whole utterances, including unpunctuated speech, negation, clarification,
//! quoted text and follow-ups. A single command bar must not turn a question
//! or a request for instruction into an edit.
use fuyafastpath::{Command, Context, Scope, resolve};

#[test]
fn spoken_teaching_requests_are_read_only() {
    for line in [
        "指引我完成留言。请在屏幕上标出能把留言发出去的那个控件，等我自己点。",
        "指导我填写这个表单",
        "我自己点，告诉我在哪",
        "扶摇，麻烦你告诉我应该在哪个地方发出这条留言",
        "请问，发送按钮在哪里？",
        "请问这个表单要填什么",
        "别替我点发送",
        "点发送之前等我自己确认",
        "怎么在这个窗口保存副本",
        "不要动鼠标，给我指路",
        "Walk me through adding a comment",
        "Tell me where to click Send",
        "Show me which field is required",
        "Do not press the switch",
        "Let me click it myself",
        "Don’t click anything",
        "What is this button?",
        "Where is the Send button?",
        "Where's the email field?",
        "Where is the Format menu",
        "Which button should I use?",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Guide, "{line}: {t:?}");
        assert!(
            t.parsed
                .commands
                .iter()
                .all(|c| matches!(c, Command::Point { .. })),
            "{line}: {t:?}"
        );
    }
}

#[test]
fn regular_questions_do_not_need_a_window() {
    for line in [
        "Where is Paris?",
        "Where is the moon",
        "Where are the Great Lakes?",
        "Who wrote Treasure Island",
        "请问北京在哪里",
        "巴黎在哪里？",
        "为什么水会结冰",
        "Ask: Open the Finder",
        "What is a push notification?",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Ask, "{line}: {t:?}");
        assert!(t.parsed.commands.is_empty());
    }
}

#[test]
fn next_stays_in_guide_and_the_user_can_still_issue_a_new_action() {
    for line in [
        "Next",
        "What next?",
        "Continue.",
        "我点了",
        "下一步？",
        "然后呢？",
        "继续",
    ] {
        let t = resolve(line, &Context::default(), Scope::Guide);
        assert_eq!(t.scope, Scope::Guide, "{line}: {t:?}");
        assert!(t.parsed.commands.is_empty());
    }
    for line in ["Click Save", "点击保存", "Show fields", "显示输入框"] {
        let t = resolve(line, &Context::default(), Scope::Guide);
        assert_eq!(t.scope, Scope::Auto, "{line}: {t:?}");
        assert!(!t.parsed.commands.is_empty());
    }
}

#[test]
fn a_dictated_value_cannot_change_scope() {
    for line in [
        "Type “Where is the Send button?”",
        "输入「请问这个页面怎么点？」",
        "Type do not click Submit",
        "输入「我自己点」",
    ] {
        let t = resolve(line, &Context::default(), Scope::Guide);
        assert_eq!(t.scope, Scope::Auto, "{line}: {t:?}");
        assert!(
            matches!(t.parsed.commands.as_slice(), [Command::TypeText { .. }]),
            "{line}: {t:?}"
        );
    }
}

#[test]
fn model_controls_do_not_call_a_provider_or_trigger_inside_dictation() {
    use fuyafastpath::Guide;
    for (text, mode) in [
        ("我现在用的是什么模型？", Guide::ModelInfo),
        ("What model am I using?", Guide::ModelInfo),
        ("使用本地模型", Guide::UseLocalModel),
        ("Switch to the local model.", Guide::UseLocalModel),
        ("仅使用本机指令", Guide::CommandsOnly),
        ("Use local commands only", Guide::CommandsOnly),
        ("切换模型", Guide::ModelSettings),
    ] {
        let route = resolve(text, &Context::default(), Scope::Web);
        assert_eq!(route.scope, Scope::Auto, "{text}");
        assert_eq!(
            route.parsed.commands,
            vec![Command::Guide { mode }],
            "{text}"
        );
        assert!(route.parsed.unresolved.is_empty());
    }
    for text in [
        "输入使用本机模型",
        "Type Use local commands only",
        "Should I use the local model?",
        "请问切换模型会怎样",
    ] {
        let route = resolve(text, &Context::default(), Scope::Auto);
        assert!(
            !route
                .parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Guide { .. })),
            "{text}"
        );
    }
}

#[test]
fn settled_reply_controls_are_literal_user_requests() {
    use fuyafastpath::Guide;
    for (text, mode) in [
        ("朗读回答", Guide::ReadAnswer),
        ("Read the answer.", Guide::ReadAnswer),
        ("继续读", Guide::ContinueReading),
        ("Continue reading", Guide::ContinueReading),
        ("复制回答", Guide::CopyAnswer),
        ("Copy your answer", Guide::CopyAnswer),
    ] {
        let route = resolve(text, &Context::default(), Scope::Ask);
        assert_eq!(route.scope, Scope::Auto, "{text}");
        assert_eq!(
            route.parsed.commands,
            vec![Command::Guide { mode }],
            "{text}"
        );
        assert!(route.parsed.unresolved.is_empty());
    }
    for text in [
        "输入复制回答",
        "Type copy the answer",
        "Ask only copy the answer",
        "Can you explain how to copy the answer?",
    ] {
        let route = resolve(text, &Context::default(), Scope::Ask);
        assert!(
            !route
                .parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Guide { .. })),
            "{text}"
        );
    }
}

#[test]
fn draft_only_authorizes_the_fields_without_turning_qualifiers_into_values() {
    for (line, value) in [
        ("姓名填入林青，先不要提交。", "林青"),
        ("Fill Full name with Mira but don't submit.", "Mira"),
        ("Fill Name with Mia, don't submit the form.", "Mia"),
        ("部门填为「研发，不提交」，别提交。", "研发，不提交"),
        ("填写完先不提交，工号填入00042。", "00042"),
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Form, "{line} -> {t:?}");
        assert!(
            matches!(t.parsed.commands.as_slice(), [Command::Fill{fields,sheet:false,..}] if fields.len()==1 && fields[0].text==value),
            "{line} -> {t:?}"
        );
    }
    for line in [
        "我的工号是 00042，请帮我填上。先不要提交。",
        "姓名是林青，工号是 00042。按这个顺序填，先不提交。",
        "Please fill in my details but don’t submit.",
        "Enter my email in the form. Do not submit it.",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Form, "{line} -> {t:?}");
        assert!(
            t.parsed
                .commands
                .iter()
                .all(|x| matches!(x, Command::Fill { .. }))
        );
    }
    for line in [
        "先别提交",
        "Don't submit the form",
        "不要填写，也不要提交",
        "Show me how to fill the form. Don't submit it.",
        "指导我填表，别提交",
        "我自己填，先不要提交",
        "勿动，填写前请不要提交",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Guide, "{line} -> {t:?}");
        assert!(
            t.parsed
                .commands
                .iter()
                .all(|x| matches!(x, Command::Point { .. }))
        );
    }
    for line in [
        "先把这张申请表保存成草稿，别提交。",
        "Save as draft, do not submit.",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Auto, "{t:?}");
        assert!(
            matches!(t.parsed.commands.as_slice(),[Command::Click{label}] if ["保存草稿","Save draft"].contains(&label.as_str()))
        );
    }
    let t = resolve(
        "Type Fill in my name. Don't submit.",
        &Context::default(),
        Scope::Auto,
    );
    assert!(matches!(
        t.parsed.commands.as_slice(),
        [Command::TypeText { .. }]
    ));
}

#[test]
fn inspecting_an_attachment_cannot_require_screen_access() {
    let ctx = Context {
        has_attachments: true,
        tables: vec!["Template.xlsx".into()],
        ..Default::default()
    };
    for line in [
        "Please inspect only the blank fields in the template first. Wait for me before making changes.",
        "先看看附件中哪些栏位还空着，别动手。",
        "Read only the attached workbook. Don't change anything.",
        "先只看一下模板，等我确认再填写",
    ] {
        let t = resolve(line, &ctx, Scope::Auto);
        assert_eq!(t.scope, Scope::Ask, "{line} {t:?}");
        if line.contains("blank") || line.contains("空着") {
            assert_eq!(
                t.parsed.commands,
                [Command::Guide {
                    mode: fuyafastpath::Guide::BlankCells
                }]
            );
        } else {
            assert!(t.parsed.commands.is_empty());
        }
    }
    for line in [
        "Show me the Save draft button.",
        "Show me the email field",
        "Show me where to fill my name",
        "Show me the switch on this screen.",
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Guide, "{line} {t:?}");
        assert!(
            t.parsed
                .commands
                .iter()
                .all(|c| matches!(c, Command::Point { .. }))
        );
    }
    assert_eq!(
        resolve("Show me a recipe for cake", &ctx, Scope::Auto).scope,
        Scope::Ask
    );
    assert_eq!(
        resolve("Show me how to attach a file", &ctx, Scope::Auto).scope,
        Scope::Guide
    );
    assert_eq!(
        resolve("Type show me a file", &ctx, Scope::Auto).scope,
        Scope::Auto
    );
}

/// “缩小窗口”是小一圈。收进程序坞要用户自己说“最小化”。
#[test]
fn shrinking_a_window_never_hides_it() {
    for (line, want) in [
        ("缩小窗口", "window_smaller"),
        ("把窗口缩小一点", "window_smaller"),
        ("把这个窗口调小一点", "window_smaller"),
        ("窗口小一点", "window_smaller"),
        ("放大窗口", "window_larger"),
        ("窗口缩小一半", "window_half"),
        ("窗口最大化", "window_fill"),
        ("把窗口放到左边", "window_left"),
        ("窗口居中", "window_center"),
        ("Make the window smaller", "window_smaller"),
    ] {
        let t = resolve(line, &Context::default(), Scope::Auto);
        assert!(
            matches!(&t.parsed.commands[..], [Command::Menu { command, .. }] if command == want),
            "{line}: {:?}",
            t.parsed.commands
        );
    }
    let t = resolve("最小化窗口", &Context::default(), Scope::Auto);
    assert!(
        matches!(&t.parsed.commands[..], [Command::Menu { command, .. }] if command == "minimize"),
        "{:?}",
        t.parsed.commands
    );
}
