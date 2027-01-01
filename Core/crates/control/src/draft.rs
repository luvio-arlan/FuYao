//! Saving a draft has different semantics from submitting it. A negative
//! tail can restrict the preceding edit. It cannot authorize a new action.

const DENY: &[&str] = &[
    "不需要",
    "不要",
    "不用",
    "不能",
    "不许",
    "不可",
    "不准",
    "别",
    "禁止",
    "无需",
    "勿",
    "不",
];
const SUBMIT: &[&str] = &[
    "交",
    "提交",
    "发送",
    "发布",
    "发出去",
    "点提交",
    "点击提交",
    "按提交",
    "点发送",
    "发",
];
const ENGLISH_LIMITS: &[&str] = &[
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

fn modifiers(mut tail: &str) -> &str {
    tail = tail.trim_start();
    for _ in 0..4 {
        let Some(after) = [
            "你", "再", "去", "擅自", "尝试", "继续", "直接", "自动", "帮我", "帮忙", "代我",
            "替我", "给我", "为我",
        ]
        .iter()
        .find_map(|s| tail.strip_prefix(s)) else {
            break;
        };
        tail = after.trim_start();
    }
    tail
}

/// Input is lowercased. A qualifier must consume the end of the clause.
/// Match the verb, optional modifiers and denial as a unit. A bare
/// negative elsewhere in the sentence never selects the permitted edit.
pub fn before_limit(clause: &str) -> Option<&str> {
    let line = clause.trim_end_matches(['。', '.', '！', '!', ' ']);
    if line.ends_with(|c: char| c.is_ascii()) {
        return ENGLISH_LIMITS.iter().find_map(|lim| {
            let left = line.strip_suffix(lim)?;
            if left.chars().next_back().is_some_and(char::is_alphanumeric) {
                return None;
            }
            Some(left.trim_end())
        });
    }
    let mut boundary = None;
    for (at, _) in line.char_indices().rev().take(24) {
        let mut tail = &line[at..];
        let left = line[..at].trim_end();
        // 请 in 申请 belongs to the subject of the clause.
        if left.is_empty() || left.ends_with(['。', '，', ',', ';', '；']) {
            tail = tail.trim_start_matches("请");
        }
        for prefix in ["千万", "暂时", "暂", "先"] {
            if let Some(body) = tail.strip_prefix(prefix) {
                tail = body.trim_start();
            }
        }
        if DENY
            .iter()
            .filter_map(|negative| tail.strip_prefix(negative))
            .any(|rest| SUBMIT.contains(&modifiers(rest)))
        {
            boundary = Some(left);
        }
    }
    boundary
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
        "存到草稿",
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

/// A ceiling, never a positive permission. Only the user's unquoted
/// instructions can grant or withhold an action. Both routes use this check.
#[derive(Default, Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    pub read_only: bool,
    pub no_submit: bool,
}

/// Keep a boundary in place of each quote so words on opposite sides cannot
/// join. Unbalanced quotes can't be used to hide a negative instruction.
pub fn outside(text: &str) -> Option<String> {
    let mut end = None;
    let mut visible = String::new();
    for ch in text.chars() {
        if let Some(close) = end {
            if ch == close {
                end = None;
            }
            continue;
        }
        end = match ch {
            '「' => Some('」'),
            '“' => Some('”'),
            '‘' => Some('’'),
            '《' => Some('》'),
            '"' => Some('"'),
            _ => None,
        };
        visible.push(if end.is_some() { ' ' } else { ch });
    }
    end.is_none().then_some(visible)
}

pub fn limits(text: &str) -> Limits {
    let visible = outside(text);
    let lower = visible.as_deref().unwrap_or(text).to_ascii_lowercase();
    let mut limits = Limits {
        read_only: visible.is_none() && lower.contains(['填', '写', '改', '存', '交']),
        no_submit: ENGLISH_LIMITS.iter().any(|s| lower.contains(s)),
    };
    limits.read_only |= read_only(&lower);
    for &word in DENY {
        for (index, _) in lower.match_indices(word) {
            if word == "别" && lower[..index].ends_with(['分', '特', '辨', '识', '类']) {
                continue;
            }
            let tail = modifiers(lower[index..].trim_start_matches(word));
            if SUBMIT.iter().any(|x| tail.starts_with(x)) {
                limits.no_submit = true;
            } else if [
                "把", "将", "点", "操作", "按", "动", "填", "改", "写", "录入", "输入", "存",
                "保存", "执行", "打开", "删除", "修改", "编辑", "代填", "更改", "更换",
            ]
            .iter()
            .any(|x| tail.starts_with(x))
            {
                limits.read_only = true;
            }
        }
    }
    limits
}

fn read_only(lower: &str) -> bool {
    if [
        "只指给我",
        "只给我指",
        "只告诉我",
        "只看不动",
        "只做指引",
        "只演示",
        "我自己填",
        "我来填",
        "自己来填",
        "我自己点",
        "我来点",
        "先别动",
        "等我确认",
        "等我自己",
        "不要操作",
        "别替我",
        "不要替我",
        "别动手",
        "不想填",
        "不用动手",
    ]
    .iter()
    .any(|s| lower.contains(s))
    {
        return true;
    }
    let statement = lower.trim().strip_prefix("我的").unwrap_or(lower.trim());
    statement.split_once('是').is_some_and(|(label, value)| {
        crate::known_field(label)
            && !value.contains([',', '，', '、', ';', '；', '填', '写', '录', '入'])
    }) || (lower.contains(['填', '写'])
        && [
            "不知道",
            "没想好",
            "哪个都行",
            "随便",
            "你决定",
            "未知",
            "待定",
            "上次那个",
            "不确定",
            "不记得",
            "忘了",
            "还是",
            "或者",
            "也许",
        ]
        .iter()
        .any(|s| lower.contains(s)))
}
