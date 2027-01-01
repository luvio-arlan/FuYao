//! A completion condition is not an instruction or an authorization. Derive
//! it from the user alone, even if the whole request needed a planner.
use super::{Command, Context, FieldValue, assignment, prefix, suffix};
use crate::Scope;
use serde::Serialize;

#[derive(Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum CompletionGoal {
    Answer,
    Unresolved,
    Draft {
        #[serde(skip_serializing_if = "Option::is_none")]
        window: Option<String>,
        fields: Vec<FieldValue>,
    },
    Fields {
        fields: Vec<FieldValue>,
    },
    Url {
        url: String,
    },
}

fn titled_draft(line: &str) -> Option<CompletionGoal> {
    let raw = prefix(line, &["请帮我", "帮我", "请", "please "])
        .unwrap_or(line)
        .trim();
    let (window, label, title) = if let Some(title) = prefix(
        raw,
        &[
            "save a draft titled ",
            "save a draft named ",
            "save a draft with the title ",
            "save draft titled ",
            "create a draft titled ",
        ],
    ) {
        (None, "Title", title)
    } else {
        let (location, rest) = raw.split_once('以')?;
        let window = if location.is_empty() {
            None
        } else {
            let name = location
                .strip_prefix('在')?
                .trim_end_matches(['里', '中', '上']);
            Some(super::label(name)?)
        };
        let title = suffix(
            rest,
            &[
                "为题存一份草稿",
                "为题存个草稿",
                "为题存草稿",
                "为题保存草稿",
                "为题保存一份草稿",
                "为标题保存草稿",
                "为题存为草稿",
            ],
        )?;
        (window, "标题", title)
    };
    let title = assignment::value(title)?;
    Some(CompletionGoal::Draft {
        window,
        fields: vec![FieldValue {
            label: label.into(),
            text: title.to_owned(),
        }],
    })
}

pub fn completion_goal(text: &str) -> CompletionGoal {
    use CompletionGoal::*;
    let text = text.trim();
    if text.is_empty() || text.len() > 16_384 {
        return Unresolved;
    }
    let turn = crate::resolve(text, &Context::default(), Scope::Auto);
    if matches!(turn.scope, Scope::Ask | Scope::Guide | Scope::Web) {
        return Answer;
    }
    let line = text.trim_end_matches(['。', '!', '！', ' ']);
    let lower = line.to_ascii_lowercase();
    if let Some(goal) = titled_draft(line.strip_suffix('.').unwrap_or(line)) {
        return goal;
    }
    // Don't drop the second half of a compound instruction or trust a
    // planner-selected URL when the user explicitly supplied a destination.
    let destination = prefix(line, &["打开", "访问", "open ", "go to ", "visit "])
        .unwrap_or(line)
        .trim();
    if prefix(destination, &["https://", "http://"]).is_some()
        && !destination.contains(char::is_whitespace)
        && !destination.contains(['，', '。', '；', '「', '」'])
    {
        return Url {
            url: destination.to_owned(),
        };
    }
    if turn.parsed.unresolved.is_empty() {
        match turn.parsed.commands.as_slice() {
            [
                Command::Fill {
                    fields,
                    sheet: false,
                    worksheet: None,
                },
            ] if !fields.is_empty() => {
                return Fields {
                    fields: fields.clone(),
                };
            }
            [Command::OpenUrl { url }] => return Url { url: url.clone() },
            _ => {}
        }
    }
    if [
        "草稿",
        "draft",
        "http://",
        "https://",
        "填",
        "补在",
        "保存",
        "录入",
        "写进",
        "发给",
        "输入到",
        "提交",
        "发出去",
        "发送给",
        "发布到",
        "submit ",
        "send ",
        "publish ",
        "fill in ",
        "type into ",
        "set the ",
        "update the ",
        "save the ",
        "save this ",
    ]
    .iter()
    .any(|p| lower.contains(p))
    {
        return Unresolved;
    }
    Answer
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn direct_url_and_completion_agree_without_rewriting_path_query_or_fragment() {
        let url = "https://example.com/Aa?token=Foo#Part";
        for line in [
            "请打开 https://example.com/Aa?token=Foo#Part",
            "打开Example.COM/Aa?token=Foo#Part",
        ] {
            let expected = url.to_string();
            let turn = crate::resolve(line, &Context::default(), Scope::Auto);
            assert_eq!(
                turn.parsed.commands,
                [Command::OpenUrl {
                    url: expected.clone()
                }]
            );
            assert_eq!(completion_goal(line), CompletionGoal::Url { url: expected });
        }
    }

    #[test]
    fn uncertain_edits_are_not_ordinary_conversation() {
        for line in [
            "帮我填个工号，值是00042",
            "请替我保存一下文件",
            "替我将工号补在申请上",
            "Update the department field",
            "Send the form",
            "保存草稿，然后发送",
        ] {
            assert_ne!(completion_goal(line), CompletionGoal::Answer, "{line}");
        }
    }
}
