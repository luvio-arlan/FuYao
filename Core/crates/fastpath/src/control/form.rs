use super::{Command, Context, fields, prefix, suffix};

/// A qualifier such as "don't submit" is never part of the last field.
/// Handle an explicit, affirmative edit only. A bare negative remains
/// guidance. Quoted dictation is excluded before entering this function.
pub(crate) fn draft_only(text: &str, context: &Context) -> Option<crate::Turn> {
    use crate::{Parse, Scope, Turn};
    let line = text.trim_end_matches(['。', '.', '！', '!', ' ']);
    let body = prefix(
        line,
        &["填写完先不提交，", "填好先别提交，", "只填不提交，"],
    )
    .or_else(|| {
        // A leading restriction is a separate clause. Never infer where a
        // negation ends if the user did not separate it from the command.
        let (limit, edit) = line.split_once(['。', '.', '，', ',', ';', '；'])?;
        let lower = limit.trim().to_ascii_lowercase();
        fuyacontrol::draft::before_limit(&lower)?
            .is_empty()
            .then(|| edit.trim_start())
    })
    .or_else(|| {
        let lower = line.to_ascii_lowercase();
        line.get(..fuyacontrol::draft::before_limit(&lower)?.len())
    })?
    .trim_end_matches(['，', ',', '。', '.', ' ', ';', '；']);
    let body = suffix(body, &[" but", " and", "但", "但是"])
        .unwrap_or(body)
        .trim_end_matches(['，', ',', ' ']);
    let low = body.to_ascii_lowercase();
    let mut outside = String::new();
    let mut quote = None;
    for c in low.chars() {
        if let Some(q) = quote {
            if c == q {
                quote = None;
            }
        } else {
            match c {
                '「' => quote = Some('」'),
                '“' => quote = Some('”'),
                '"' => quote = Some('"'),
                _ => outside.push(c),
            }
        }
    }
    if quote.is_some()
        || body.is_empty()
        || [
            "不", "别", "勿", "自己", "指导", "如何", "怎么", "不要", "只看", "先等", "?", "？",
            "don't", "don’t", "do not", "before ", "show ", "guide ", "how ", "where ", "should ",
            "wait ",
        ]
        .iter()
        .any(|s| outside.contains(s))
    {
        return None;
    }
    let compact = low.trim_start_matches("先");
    let named_form = prefix(compact, &["把这张", "把这个", "将这张", "将这个"])
        .and_then(|b| prefix(b, &["申请表", "表单", "表格", "表"]))
        .is_some_and(|end| matches!(end, "保存成草稿" | "存为草稿" | "保存为草稿" | "存成草稿"));
    let draft = match compact {
        "保存草稿" | "存草稿" | "保存成草稿" | "先保存草稿" | "存为草稿" | "保存为草稿" => {
            Some("保存草稿")
        }
        "save as draft"
        | "save draft"
        | "save as a draft"
        | "save the draft"
        | "save it as a draft"
        | "save this as a draft" => Some("Save draft"),
        _ if named_form => Some("保存草稿"),
        _ => None,
    };
    if let Some(name) = draft {
        return Some(Turn {
            scope: Scope::Auto,
            body: text.to_owned(),
            answer: None,
            parsed: Parse {
                commands: vec![Command::Click {
                    label: name.to_owned(),
                }],
                unresolved: vec![],
            },
        });
    }
    if let Some(turn) = missing_value(body, context).or_else(|| super::declared(body, context)) {
        return Some(turn);
    }
    if !low.contains('填')
        && !low.contains('写')
        && !low.contains("输入")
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
        answer: None,
        parsed,
    })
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
        answer: None,
    })
}
