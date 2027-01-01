use fuyafastpath::{Command, Context, Scope, resolve};

#[test]
fn walkthrough_keeps_order_and_only_points() {
    for (request, labels) in [
        (
            "请带我依次找到「姓名」、「邮箱」和「保存」。",
            vec!["姓名", "邮箱", "保存"],
        ),
        (
            "按顺序指给我看：姓名，然后是邮箱，最后是提交",
            vec!["姓名", "邮箱", "提交"],
        ),
        (
            "带我一步步找到 新建 → 收件人 → 发送",
            vec!["新建", "收件人", "发送"],
        ),
        (
            "Show me in order: First Name, Email, then Save Draft.",
            vec!["First Name", "Email", "Save Draft"],
        ),
        (
            "Walk me through “Name”, “Terms and Conditions”, then “Next”",
            vec!["Name", "Terms and Conditions", "Next"],
        ),
        (
            "Please show me where to click Save, then Done",
            vec!["Save", "Done"],
        ),
    ] {
        let turn = resolve(request, &Context::default(), Scope::Auto);
        assert_eq!(turn.scope, Scope::Guide, "{request}");
        assert!(turn.parsed.unresolved.is_empty(), "{request}");
        let points: Vec<_> = labels
            .into_iter()
            .map(|s| Command::Point { label: s.into() })
            .collect();
        assert_eq!(turn.parsed.commands, points, "{request}");
    }
}

#[test]
fn guide_language_cannot_become_an_execution_plan() {
    for prompt in [
        "依次指给我看：姓名，然后删除这些文件，然后打开邮件",
        "按顺序指给我看：用户名 → → 清空废纸篓",
        "Show me in order: Name, then click Send, then type 111",
        "Walk me through saving a draft, then email the results",
        "带我依次找到「姓名」，再点“发送”，然后打开提醒事项",
    ] {
        let result = resolve(prompt, &Context::default(), Scope::Auto);
        assert_eq!(result.scope, Scope::Guide, "{prompt}");
        assert!(
            result
                .parsed
                .commands
                .iter()
                .all(|c| matches!(c, Command::Point { .. }))
        );
    }
    for prompt in [
        "输入带我依次找到A和B",
        "Type Show me in order: Save, then Send",
    ] {
        let turn = resolve(prompt, &Context::default(), Scope::Auto);
        assert_eq!(turn.scope, Scope::Auto);
        assert!(matches!(
            turn.parsed.commands.as_slice(),
            [Command::TypeText { .. }]
        ));
    }
}

#[test]
fn speech_navigation_only_belongs_to_a_live_walkthrough() {
    use fuyafastpath::Guide;
    let ctx = Context {
        walking: true,
        ..Context::default()
    };
    for (request, mode) in [
        ("下一步。", Guide::WalkNext),
        ("Go back", Guide::WalkBack),
        ("Repeat that", Guide::WalkRepeat),
        ("请再指一下", Guide::WalkRepeat),
        ("结束指引", Guide::WalkEnd),
        ("Next step", Guide::WalkNext),
    ] {
        let result = resolve(request, &ctx, Scope::Guide);
        assert_eq!(result.scope, Scope::Guide);
        assert_eq!(
            result.parsed.commands,
            vec![Command::Guide { mode }],
            "{request}"
        );
        for (other, old) in [(&ctx, Scope::Auto), (&Context::default(), Scope::Guide)] {
            assert_ne!(
                resolve(request, other, old).parsed.commands,
                result.parsed.commands
            );
        }
    }
}
