//! Model text can only *select* a fact. Keep the original spelling, case,
//! accents, punctuation and full span. Unclear boundaries ask for a value.
//! Free-form writing and search are handled separately by the caller.
use super::{facts, mentions};

const BREAKS: &[char] = &[',', '，', '、', '。', ';', '；', '!', '！', '?', '？', '\n'];
pub(super) fn clauses(text: &str) -> impl Iterator<Item = &str> {
    text.split(BREAKS)
        .flat_map(|s| s.split(". "))
        .flat_map(|s| s.split(" and "))
        .flat_map(|s| s.split("同时"))
        .flat_map(|s| s.split("以及"))
        .flat_map(|s| s.split("然后"))
}

fn left(s: &str) -> bool {
    let Some(c) = s.chars().next_back() else {
        return true;
    };
    if BREAKS.contains(&c) || ":：=（(".contains(c) {
        return true;
    }
    if [
        "填",
        "填入",
        "填上",
        "填成",
        "填写",
        "输入",
        "写上",
        "写成",
        "写入",
        "写",
        "是",
        "为",
        "叫",
        "用",
        "把",
        "改成",
        "改为",
        "设为",
        "设置成",
        "换成",
        "来自",
        "住在",
        "选",
        "选用",
    ]
    .iter()
    .any(|v| s.trim_end().ends_with(v))
    {
        return true;
    }
    if !c.is_whitespace() {
        return false;
    }
    let previous = s.split_whitespace().next_back().unwrap_or_default();
    previous.is_empty()
        || previous.ends_with([':', '：', '=', ',', ';', '.'])
        || matches!(
            previous,
            "as" | "is"
                | "in"
                | "at"
                | "to"
                | "of"
                | "from"
                | "with"
                | "put"
                | "type"
                | "enter"
                | "add"
                | "set"
                | "insert"
                | "write"
                | "use"
                | "fill"
                | "choose"
                | "called"
                | "named"
                | "and"
                | "then"
        )
        || facts(previous) != 0
}

fn right(s: &str) -> bool {
    let Some(c) = s.chars().next() else {
        return true;
    };
    if BREAKS.contains(&c) || "）)".contains(c) || s == "." || s.starts_with(". ") {
        return true;
    }
    if fuyacontrol::draft::before_limit(s.trim_start()).is_some_and(str::is_empty) {
        return true;
    }
    if [
        "填",
        "写",
        "请输入",
        "输入",
        "作为",
        "放到",
        "放在",
        "这个",
        "即可",
        "就行",
        "然后",
        "同时",
        "再填",
        "并填",
        "以及",
        "不要提交",
    ]
    .iter()
    .any(|v| s.trim_start().starts_with(v))
    {
        return true;
    }
    if !c.is_whitespace() {
        return false;
    }
    let next = s
        .split_whitespace()
        .next()
        .unwrap_or_default()
        .trim_end_matches(['.', ',', ';', '!', '?']);
    matches!(
        next,
        "" | "in"
            | "into"
            | "to"
            | "as"
            | "for"
            | "on"
            | "under"
            | "at"
            | "and"
            | "then"
            | "now"
            | "please"
            | "here"
            | "without"
            | "instead"
            | "but"
    )
}

fn quoted(before: &str, after: &str) -> Option<bool> {
    for (a, b) in [
        ('「', '」'),
        ('“', '”'),
        ('"', '"'),
        ('\'', '\''),
        ('‘', '’'),
        ('《', '》'),
    ] {
        if before.ends_with(a) || after.starts_with(b) {
            return Some(before.ends_with(a) && after.starts_with(b));
        }
        // An interior word of a quoted value is not the full value.
        if a != b
            && before
                .rsplit_once(a)
                .is_some_and(|(_, rest)| !rest.contains(b))
        {
            return Some(false);
        }
        if a == '"' && before.matches(a).count() % 2 == 1 {
            return Some(false);
        }
    }
    None
}

/// Match using the untouched string. Only the surrounding words are folded.
pub(super) fn supplied(raw: &str, text: &str, label: &str, kind: u32, require_pair: bool) -> bool {
    if text.is_empty() || text.trim() != text || raw.len() > 65536 || text.len() > raw.len() {
        return false;
    }
    let value = text.to_lowercase();
    let placeholder = value == label
        || (facts(&value) & kind) != 0
        || matches!(
            value.as_str(),
            "it" | "that"
                | "there"
                | "this"
                | "them"
                | "my"
                | "me"
                | "please"
                | "the"
                | "your"
                | "their"
                | "in"
                | "here"
                | "field"
                | "fill"
                | "you"
                | "myself"
                | "我的"
                | "本人"
                | "那个"
                | "这里"
                | "这个"
                | "上面"
                | "自己"
        );
    raw.match_indices(text).take(32).any(|(i, _)| {
        let (before, after) = (&raw[..i], &raw[i + text.len()..]);
        let is_quoted = quoted(before, after);
        if is_quoted == Some(false) || (is_quoted.is_none() && placeholder) {
            return false;
        }
        let (before, after) = (before.to_lowercase(), after.to_lowercase());
        if is_quoted.is_none()
            && (!left(&before)
                || !right(&after)
                || fuyacontrol::field::inside_word(&before, &raw[i..]))
        {
            return false;
        }
        if !require_pair {
            return true;
        }
        let near = |clause: &str| mentions(clause, label) || facts(clause) & kind != 0;
        clauses(&before).last().is_some_and(near) || clauses(&after).next().is_some_and(near)
    })
}
