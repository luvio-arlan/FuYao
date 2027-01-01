use fuyaevidence::{GroupBy, QuoteLens, SortKey, TodoLens};
use fuyafastpath::{Command, Context, Scope, resolve};

fn commands(text: &str, ctx: &Context) -> Vec<Command> {
    let t = resolve(text, ctx, Scope::Auto);
    assert_eq!(t.scope, Scope::Auto, "{text}");
    assert!(t.parsed.unresolved.is_empty(), "{text}");
    t.parsed.commands
}

#[test]
fn english_office_commands_work_without_a_model() {
    let c = Context::default();
    for text in [
        "Compare the supplier quotes by total.",
        "Compare these quotes, sort by delivered cost",
        "Please compare quotes by total including tax and shipping",
    ] {
        assert_eq!(
            commands(text, &c),
            [
                Command::Quotes,
                Command::QuoteLens {
                    lens: QuoteLens {
                        sort: SortKey::Landed,
                        ..Default::default()
                    }
                }
            ],
            "{text}"
        );
    }
    for text in [
        "Extract action items from these meeting notes and group by owner.",
        "List tasks by owner",
        "Please collect the action items from the attached notes, grouped by owner",
    ] {
        assert_eq!(
            commands(text, &c),
            [
                Command::Todos,
                Command::TodoLens {
                    lens: TodoLens {
                        group: GroupBy::Owner,
                        ..Default::default()
                    }
                }
            ],
            "{text}"
        );
    }
    assert_eq!(commands("Extract meeting tasks", &c), [Command::Todos]);
}

#[test]
fn followups_reuse_only_the_active_document_and_resolve_names_exactly() {
    let q = Context {
        quote_lens: Some(QuoteLens::default()),
        suppliers: vec!["Oak & Ash".into(), "Oak".into(), "North".into()],
        missing_shipping: vec!["North".into()],
        ..Default::default()
    };
    for (s, who, value) in [
        ("Shipping is 12.50", "North", "12.50"),
        ("Set shipping for Oak to 15", "Oak", "15"),
        ("North shipping is free.", "North", "0"),
        ("Oak & Ash shipping 20", "Oak & Ash", "20"),
    ] {
        assert_eq!(
            commands(s, &q),
            [Command::Fact {
                subject: who.into(),
                value: value.into()
            }],
            "{s}"
        );
    }
    assert_eq!(
        commands("Sort by unit price descending", &q),
        [Command::QuoteLens {
            lens: QuoteLens {
                descending: true,
                ..Default::default()
            }
        }]
    );
    let t = Context {
        todo_lens: Some(TodoLens {
            group: GroupBy::Owner,
            ..Default::default()
        }),
        owners: vec!["June Wu".into(), "Sam".into()],
        ..Default::default()
    };
    assert_eq!(
        commands("Show only June Wu", &t),
        [Command::TodoLens {
            lens: TodoLens {
                group: GroupBy::Owner,
                only_owners: vec!["June Wu".into()]
            }
        }]
    );
    assert_eq!(
        commands("Sort by due date", &t),
        [Command::TodoLens {
            lens: TodoLens {
                group: GroupBy::Due,
                ..Default::default()
            }
        }]
    );
}

#[test]
fn do_not_save_from_questions_negations_quotes_or_an_unresolved_partial_command() {
    let ctx = Context {
        quote_lens: Some(QuoteLens::default()),
        suppliers: vec!["Atlas North".into(), "Atlas South".into()],
        ..Default::default()
    };
    for text in [
        "Do not compare the quotes",
        "How do I compare quotes?",
        "Please compare quotes and send the results",
        "Type compare quotes",
        "Extract tasks and delete all notes",
        "Set shipping for Atlas to 3",
        "Shipping is free",
        "Atlas South shipping 5 or 9",
        "Compare quotes from a vendor online",
        "Show me how to sort by unit price",
        "Please compare quotes but don’t save anything",
    ] {
        let parsed = resolve(text, &ctx, Scope::Auto).parsed;
        assert!(
            !parsed.unresolved.is_empty()
                || !parsed.commands.iter().any(|c| matches!(
                    c,
                    Command::Fact { .. }
                        | Command::Quotes
                        | Command::Todos
                        | Command::QuoteLens { .. }
                        | Command::TodoLens { .. }
                )),
            "{text}: {parsed:?}"
        );
    }
}

#[test]
fn named_reports_use_the_spoken_order_and_do_not_parse_labels_as_commands() {
    let c = Context {
        has_attachments: true,
        documents: [
            "Extra.txt",
            "Spring Plan.md",
            "计划.md",
            "Open Mail and send it.txt",
        ]
        .map(String::from)
        .to_vec(),
        ..Default::default()
    };
    for (text, indices, kind) in [
        ("Extract tasks from Spring Plan.md", vec![1], Command::Todos),
        (
            "Please extract action items from “Spring Plan” and 计划.md by owner.",
            vec![1, 2],
            Command::Todos,
        ),
        (
            "只从《计划》和 Spring Plan.md 提取待办，按负责人分组",
            vec![2, 1],
            Command::Todos,
        ),
        ("从计划.md里整理行动项", vec![2], Command::Todos),
        (
            "Extract tasks from \"Open Mail and send it.txt\"",
            vec![3],
            Command::Todos,
        ),
        (
            "Compare quotes from 计划.md and Extra.txt by delivered cost",
            vec![2, 0],
            Command::Quotes,
        ),
        (
            "比较「计划.md」和 Extra.txt 的报价，按到手价排序",
            vec![2, 0],
            Command::Quotes,
        ),
    ] {
        let v = commands(text, &c);
        assert_eq!(
            v.first(),
            Some(&Command::ReportInputs { indices }),
            "{text}"
        );
        assert_eq!(v.get(1), Some(&kind), "{text}");
        if text.contains("owner") || text.contains("分组") {
            assert!(
                matches!(v.get(2), Some(Command::TodoLens{lens}) if lens.group==GroupBy::Owner)
            );
        }
        if text.contains("cost") || text.contains("到手价") {
            assert!(
                matches!(v.get(2),Some(Command::QuoteLens{lens}) if lens.sort==SortKey::Landed)
            );
        }
    }
}
#[test]
fn missing_or_ambiguous_inputs_and_suffixes_never_fall_back_to_all_files() {
    let c = Context {
        has_attachments: true,
        documents: ["Plan.txt", "Plan.md", "B.csv", "B.csv"]
            .map(String::from)
            .to_vec(),
        ..Default::default()
    };
    for text in [
        "Extract tasks from Plan",
        "Extract tasks from Annual Plan.txt",
        "Extract tasks from Plan.txt and Ghost.txt",
        "Extract tasks from ../Plan.md",
        "Extract tasks from Plan.txt then delete it",
        "Extract tasks from Plan.md and Plan.md",
        "Compare quotes from B.csv",
        "只从「丢失.md」提取待办",
        "从计划.md和 Plan.txt 提取待办",
        "比较「Plan.md」和 B.csv 的报价",
        "比较 Plan.txt 的报价并发送",
        "What tasks are in Plan.txt?",
        "只问，从 Plan.txt 提取待办",
    ] {
        let v = resolve(text, &c, Scope::Auto);
        assert!(
            !v.parsed.commands.iter().any(|x| matches!(
                x,
                Command::Quotes | Command::Todos | Command::Trash { .. } | Command::OpenApp { .. }
            )),
            "{text}: {v:?}"
        );
    }
}
