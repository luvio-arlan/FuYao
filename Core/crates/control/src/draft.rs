//! Saving a draft has different semantics from submitting it. A negative
//! tail can restrict the preceding edit. It cannot authorize a new action.

pub const LIMITS: &[&str] = &[
    "先不要点击提交",
    "先别点击提交",
    "不要点击提交",
    "不要点提交",
    "先别点提交",
    "别点提交",
    "先不要提交",
    "先不提交",
    "先别提交",
    "暂不提交",
    "不要提交",
    "别提交",
    "不提交",
    "先不要发出去",
    "先别发出去",
    "不要发出去",
    "不用发出去",
    "先不用发",
    "先不要发",
    "先别发",
    "不用发",
    "先不要发送",
    "先别发送",
    "不要发送",
    "别发送",
    "不发送",
    "先别发布",
    "不要发布",
    "先不发布",
    "不发布",
    "without submitting the form",
    "without submitting it",
    "without submitting",
    "without sending it",
    "without sending",
    "without publishing it",
    "without publishing",
    "don't click submit",
    "do not click submit",
    "don’t click submit",
    "don't submit this form",
    "do not submit this form",
    "don’t submit this form",
    "don't submit the form",
    "do not submit the form",
    "do not submit it",
    "don’t submit it",
    "don't submit it",
    "don't submit",
    "don’t submit",
    "do not submit",
    "don't send",
    "don’t send",
    "do not send",
    "don't publish",
    "don’t publish",
    "do not publish",
    "leave the form open",
];

pub fn label(key: &str) -> bool {
    matches!(
        key,
        "存草稿"
            | "保存草稿"
            | "存为草稿"
            | "保存为草稿"
            | "存成草稿"
            | "保存成草稿"
            | "save draft"
            | "save as draft"
            | "save as a draft"
            | "save the draft"
    )
}

/// Input is lowercased. A qualifier must consume the end of the clause.
pub fn before_limit(clause: &str) -> Option<&str> {
    let line = clause.trim_end_matches(['。', '.', '！', '!', ' ']);
    LIMITS.iter().find_map(|lim| {
        let left = line.strip_suffix(lim)?;
        if lim.is_ascii() && left.chars().next_back().is_some_and(char::is_alphanumeric) {
            return None;
        }
        Some(left.trim_end())
    })
}

pub fn requested(goal: &str) -> bool {
    let goal = goal.trim();
    [
        "save as draft",
        "save draft",
        "save as a draft",
        "save the draft",
        "save this as a draft",
        "save it as a draft",
        "存草稿",
        "保存草稿",
        "存为草稿",
        "存成草稿",
        "保存成草稿",
        "保存为草稿",
    ]
    .iter()
    .any(|phrase| goal.contains(phrase))
}

/// 要存草稿时不能按的键：交出去的、丢掉的，还有另一种保存。
/// 写信、选收件人这些路上的步骤照常做，不算。
pub const RIVALS: &[&str] = &[
    "提交", "发送", "发布", "发出", "发表", "放弃", "丢弃", "删除", "保存", "submit", "send",
    "publish", "discard", "delete", "save",
];
