use super::{Command, Context, fields, prefix, suffix};

/// A qualifier such as "don't submit" is never part of the last field.
/// Handle an explicit, affirmative edit only. A bare negative remains
/// guidance. Quoted dictation is excluded before entering this function.
pub(crate) fn draft_only(text: &str, context: &Context) -> Option<crate::Turn> {
    use crate::{Parse, Scope, Turn};
    let line = text.trim_end_matches(['。', '.', '！', '!', ' ']);
    // A partial ASR turn may end at the very start of a condition. Only
    // trim connectors that precede a fully parsed restriction below.
    if (line.ends_with(['，', ',', ';', '；', '、'])
        || suffix(line, &["但", "但是", " and", " but"]).is_some())
        && let Some(rest) = fuyacontrol::draft::outside(line)
        && (rest.contains("草稿") || rest.to_ascii_lowercase().contains("draft"))
    {
        return Some(Turn::read_only(Scope::Form, text));
    }
    let limited = prefix(
        line,
        &["填写完先不提交，", "填好先别提交，", "只填不提交，"],
    )
    .or_else(|| {
        // A leading restriction is a separate clause. Never infer where a
        // negation ends if the user did not separate it from the command.
        let (limit, edit) = line.split_once(['。', '.', '，', ',', ';', '；'])?;
        let lower = limit.trim().to_ascii_lowercase();
        let subject = fuyacontrol::draft::before_limit(&lower)?;
        (subject.is_empty() || form_name(subject)).then(|| edit.trim_start())
    })
    .or_else(|| {
        let lower = line.to_ascii_lowercase();
        line.get(..fuyacontrol::draft::before_limit(&lower)?.len())
    });
    let body = limited
        .unwrap_or(line)
        .trim_end_matches(['，', ',', '。', '.', ' ', ';', '；']);
    let body = suffix(body, &[" but", " and", "但", "但是"])
        .unwrap_or(body)
        .trim_end_matches(['，', ',', ' ']);
    let body = prefix(body, &["帮我", "帮忙", "麻烦", "请"])
        .unwrap_or(body)
        .trim_start();
    let low = body.to_ascii_lowercase();
    let outside = fuyacontrol::draft::outside(&low)?;
    if body.is_empty()
        || [
            "不",
            "别",
            "勿",
            "自己",
            "指导",
            "如何",
            "怎么",
            "只看",
            "先等",
            "?",
            "？",
            "提交",
            "发出去",
            "发布",
            "发送",
            "然后",
            "并且",
            "don't",
            "don’t",
            "do not",
            "before ",
            "show ",
            "guide ",
            "how ",
            "where ",
            "should ",
            "wait ",
            "submit",
            "send ",
            "publish",
        ]
        .iter()
        .any(|s| outside.contains(s))
    {
        return None;
    }
    // Only a complete, separate, final save clause can extend a fill.
    // Segmentation honors quotes. A truncated or ambiguous prefix must
    // never authorize the save by itself.
    let parts = super::segments(body)?;
    if parts.len() > 1
        && let Some(last) = parts.last()
        && let Some(label) = draft_name(&last.to_ascii_lowercase())
    {
        if context.has_attachments
            || !context.tables.is_empty()
            || context.quote_lens.is_some()
            || context.todo_lens.is_some()
        {
            return Some(Turn::read_only(Scope::Guide, text));
        }
        let edits = body
            .strip_suffix(last)?
            .trim_end()
            .strip_suffix(['，', ',', ';', '；', '、', '\n'])?;
        let Some(
            fill @ Command::Fill {
                sheet: false,
                worksheet: None,
                ..
            },
        ) = fields(edits, context)
        else {
            return Some(Turn::read_only(Scope::Form, text));
        };
        return Some(Turn {
            scope: Scope::Auto,
            body: text.to_owned(),
            form: None,
            answer: None,
            parsed: Parse {
                commands: vec![
                    fill,
                    Command::Click {
                        label: label.to_owned(),
                    },
                ],
                unresolved: vec![],
            },
        });
    }
    if let Some(name) = draft_name(&low) {
        return Some(Turn {
            scope: Scope::Auto,
            body: text.to_owned(),
            form: None,
            answer: None,
            parsed: Parse {
                commands: vec![Command::Click {
                    label: name.to_owned(),
                }],
                unresolved: vec![],
            },
        });
    }
    limited?;
    if let Some(turn) = missing_value(body, context).or_else(|| super::declared(body, context)) {
        return Some(turn);
    }
    if !low.contains('填')
        && !low.contains('写')
        && !low.contains("输入")
        && !low.contains("录入")
        && !low.contains("改成")
        && !low.contains("改为")
        && !["fill ", "enter ", "put ", "set "]
            .iter()
            .any(|s| low.starts_with(s))
    {
        return None;
    }
    let edit = fields(body, context).filter(|x| {
        matches!(
            x,
            Command::Fill {
                sheet: false,
                worksheet: None,
                ..
            }
        )
    });
    let parsed = if let Some(command) = edit {
        Parse {
            commands: vec![command],
            unresolved: vec![],
        }
    } else {
        Parse {
            commands: vec![],
            unresolved: vec![text.to_owned()],
        }
    };
    Some(Turn {
        scope: Scope::Form,
        body: text.to_owned(),
        form: None,
        answer: None,
        parsed,
    })
}

fn form_name(text: &str) -> bool {
    let noun = prefix(text, &["这张", "这个", "这份"]).unwrap_or(text);
    matches!(noun, "表" | "表格" | "表单" | "申请" | "申请表")
}

/// The entire affirmative clause must be a save operation. It may name a
/// form, not an arbitrary target, and must not leave another action behind.
fn draft_name(text: &str) -> Option<&'static str> {
    let s = prefix(text, &["先只", "先", "只"]).unwrap_or(text);
    let s = suffix(s, &["就好", "即可", "就行"]).unwrap_or(s);
    if matches!(
        s,
        "save as draft"
            | "save draft"
            | "save as a draft"
            | "save the draft"
            | "save it as a draft"
            | "save this as a draft"
    ) {
        return Some("Save draft");
    }
    if let Some(button) = prefix(s, &["点击", "点一下", "点下", "点按", "点"]) {
        return fuyacontrol::draft::label(super::literal(button)).then_some("保存草稿");
    }
    let s = prefix(s, &["把", "将"]).unwrap_or(s);
    let noun = suffix(
        s,
        &[
            "保存成草稿",
            "保存为草稿",
            "保存草稿",
            "存为草稿",
            "存成草稿",
            "存到草稿",
            "存个草稿",
            "存一份草稿",
            "存草稿",
        ],
    )?;
    (noun.is_empty() || form_name(noun)).then_some("保存草稿")
}

/// No inferred facts and no dialogue history. A short, unambiguous request
/// can ask for a missing value. The live UI must still contain this label.
pub(crate) fn missing_value(text: &str, context: &Context) -> Option<crate::Turn> {
    use crate::{Parse, Scope, Turn};
    if context.has_attachments || !context.tables.is_empty() {
        return None;
    }
    let phrase = text.trim_end_matches(['。', '，', '.', '!', '！', '?', '？', ' ']);
    let name = if let Some(rest) = prefix(
        phrase,
        &[
            "fill in my ",
            "fill in the ",
            "fill in ",
            "fill my ",
            "fill the ",
        ],
    ) {
        suffix(rest, &[" field", " box"]).unwrap_or(rest)
    } else {
        let rest = if let Some(q) = prefix(phrase, &["再把", "把", "将"]) {
            let n = suffix(
                q,
                &[
                    "填上",
                    "填好",
                    "填一下",
                    "补上",
                    "补齐",
                    "填一填",
                    "填写一下",
                    "填写",
                ],
            )?;
            suffix(n, &["也顺便", "顺便", "也", "先"]).unwrap_or(n)
        } else {
            prefix(phrase, &["填写一下", "填写", "补上"])?
        };
        let rest = prefix(rest, &["我的"]).unwrap_or(rest);
        suffix(rest, &["这一栏", "那一栏", "一栏", "输入框"]).unwrap_or(rest)
    }
    .trim();
    let low = name.to_ascii_lowercase();
    if name.chars().count() > 36
        || super::workbook::address(name)
        || name
            .chars()
            .any(|c| !(c.is_alphanumeric() || " -_".contains(c)))
        || [
            "填", "别", "不", "勿", "自己", "并", "提交", "发送", "附件", "文件", "表单", "表格",
            "这张", "这个", "和", "以及", "已有", "如何", "怎么", "收到", "不用", "填入", "好吗",
            "吗", "那里", "这儿", "一下", "后再",
        ]
        .iter()
        .any(|s| low.contains(s))
        || low.split_ascii_whitespace().any(|x| {
            matches!(
                x,
                "and"
                    | "or"
                    | "not"
                    | "then"
                    | "your"
                    | "their"
                    | "attached"
                    | "attachment"
                    | "form"
                    | "application"
                    | "table"
                    | "spreadsheet"
                    | "sheet"
                    | "workbook"
                    | "document"
                    | "file"
                    | "blank"
                    | "blanks"
                    | "from"
                    | "using"
                    | "with"
                    | "without"
                    | "in"
                    | "it"
                    | "that"
                    | "this"
                    | "only"
                    | "fields"
                    | "for"
                    | "to"
                    | "details"
                    | "information"
                    | "submit"
                    | "all"
                    | "everything"
            )
        })
    {
        return None;
    }
    let label = super::label(name)?;
    Some(Turn {
        scope: Scope::Form,
        body: text.to_owned(),
        parsed: Parse {
            commands: vec![Command::RequestField { label }],
            unresolved: Vec::new(),
        },
        form: None,
        answer: None,
    })
}
