//! Possible ASR substitutions. Isolated from parse() and resolve(): this
//! request returns data for an explicit local question, never a command.
use crate::{Command, Context, FieldValue, Scope, control::draft_only};

pub fn voice_draft(text: &str) -> Vec<FieldValue> {
    suggestion(text.trim()).unwrap_or_default()
}

fn suggestion(text: &str) -> Option<Vec<FieldValue>> {
    if text.len() > 512 || text.contains(['“', '”', '「', '」', '《', '》', '"', '\n', '?', '？'])
    {
        return None;
    }
    let lower = text.to_ascii_lowercase();
    let body = fuyacontrol::draft::before_limit(&lower)?;
    if [
        "提交",
        "发送",
        "确认",
        "执行",
        "点击",
        "删除",
        "取消",
        "发给",
        "都不",
        "不要",
        "拒绝",
        " and click",
        " and send",
        " then ",
        " submit",
        " delete",
        " don't",
        " do not",
    ]
    .iter()
    .any(|s| body.contains(s))
    {
        return None;
    }
    let corrected = if body.contains("田入") {
        // Never edit an apparent homophone inside a value. Each replacement
        // must account for exactly one field boundary.
        if body.contains(['填', '写', '改', '补']) {
            return None;
        }
        text.replace("田入", "填入")
    } else {
        let start = ["send ", "said "]
            .iter()
            .find(|word| lower.starts_with(**word))?;
        format!("Set {}", text.get(start.len()..)?)
    };
    let mut turn = draft_only(&corrected, &Context::default())?;
    if turn.scope != Scope::Form
        || !turn.parsed.unresolved.is_empty()
        || turn.parsed.commands.len() != 1
    {
        return None;
    }
    let Command::Fill {
        fields,
        sheet: false,
        worksheet: None,
    } = turn.parsed.commands.pop()?
    else {
        return None;
    };
    // Very short multi-field drafts only. "Send name to Jamie" on its own
    // may be an intended communication. Never guess that it is an edit.
    if !(2..=4).contains(&fields.len())
        || (body.contains("田入") && fields.len() != body.matches("田入").count())
    {
        return None;
    }
    let mut seen = std::collections::HashSet::new();
    for f in &fields {
        if !fuyacontrol::known_field(&f.label)
            || !seen.insert(f.label.to_lowercase())
            || f.text.chars().count() > 48
            || f.text.chars().any(char::is_control)
        {
            return None;
        }
    }
    Some(fields)
}
