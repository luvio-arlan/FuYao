//! All-or-nothing field assignments. Split only outside balanced quotes,
//! validate all labels and values, and leave uncertain references to the
//! normal resolver. Dictation never uses these sentence rules.
use super::{
    Command, Context, FieldValue, compound, label, literal, prefix, segments, suffix, workbook,
};

fn outside<'a>(s: &'a str, separators: &[&str]) -> Option<(&'a str, &'a str)> {
    let mut quote = None;
    for (i, c) in s.char_indices() {
        if let Some(q) = quote {
            if c == q {
                quote = None;
            }
            continue;
        }
        match c {
            '「' => quote = Some('」'),
            '“' => quote = Some('”'),
            '"' => quote = Some('"'),
            '《' => quote = Some('》'),
            '‘' => quote = Some('’'),
            _ => {
                let tail = s.get(i..)?;
                if let Some(rest) = prefix(tail, separators) {
                    return Some((s.get(..i)?, rest));
                }
            }
        }
    }
    None
}

pub(super) fn value(raw: &str) -> Option<&str> {
    let raw = raw.trim().trim_start_matches([':', '：', ' ']);
    let raw = raw.strip_suffix(['。', '.']).unwrap_or(raw).trim_end();
    let raw = raw
        .strip_suffix('吧')
        .filter(|before| {
            before.ends_with(['」', '”', '’', '"', '》', ' '])
                || before
                    .chars()
                    .next_back()
                    .is_some_and(|ch| ch.is_ascii_digit())
        })
        .unwrap_or(raw)
        .trim_end();
    let text = literal(raw);
    if text.trim().is_empty()
        || text.len() > 16_384
        || text.chars().any(|c| c.is_control() && c != '\n')
    {
        return None;
    }
    if raw != text {
        // Reject an extra clause after a closed quote.
        let end = raw.chars().last()?;
        if end != '\'' && text.contains(end) {
            return None;
        }
        return Some(text);
    }
    let low = text.to_ascii_lowercase();
    if !text.chars().any(char::is_alphanumeric)
        || compound(text)
        || text.contains(['「', '」', '“', '”', '"', '。', '！', '!', '?', '？'])
        || [
            ". ",
            "然后",
            "再按",
            "并发",
            "并点",
            "后点",
            "提交",
            "别动",
            "不用",
            "未知",
            "不知道",
            "待定",
            "上次那个",
            "不确定",
            "不记得",
            "忘了",
            "还是",
            "或者",
            "也许",
            "随便",
            "但不",
            " and press",
            " and leave",
            " do not",
            " without ",
            " before ",
            " followed by ",
        ]
        .iter()
        .any(|p| low.contains(p))
        || matches!(
            low.as_str(),
            "that"
                | "it"
                | "this"
                | "them"
                | "myself"
                | "there"
                | "here"
                | "these"
                | "those"
                | "那个"
                | "这个"
                | "它"
                | "上面"
                | "这里"
                | "我的"
                | "刚才的"
                | "刚才那个"
                | "一样"
                | "一下"
        )
        || low.starts_with("my ")
        || low.starts_with("your ")
        || low.starts_with("the same")
    {
        return None;
    }
    Some(text)
}

fn en_pair(part: &str, reverse: bool) -> Option<(&str, &str)> {
    if reverse {
        let p = prefix(part, &["put ", "enter "]).unwrap_or(part);
        let (text, name) = outside(p, &[" in ", " into ", " as ", " for "])?;
        let name = name.trim_end_matches(['。', '.', ' ']);
        let name = prefix(name, &["the ", "my "]).unwrap_or(name);
        let name = suffix(name, &[" field", " box"]).unwrap_or(name);
        let low = name.to_ascii_lowercase();
        if name.is_empty()
            || low.split_ascii_whitespace().any(|w| {
                matches!(
                    w,
                    "a" | "an"
                        | "and"
                        | "in"
                        | "as"
                        | "from"
                        | "to"
                        | "with"
                        | "the"
                        | "my"
                        | "your"
                        | "on"
                        | "of"
                        | "for"
                        | "at"
                        | "seconds"
                        | "minutes"
                        | "hours"
                        | "days"
                        | "form"
                        | "table"
                        | "file"
                        | "charge"
                        | "here"
                        | "then"
                        | "it"
                        | "this"
                        | "that"
                        | "place"
                )
            })
            || name.contains(['.', ':', '/', '\\', '@', '“', '”', '"'])
        {
            return None;
        }
        Some((name, text))
    } else {
        let p = prefix(part, &["fill in ", "fill ", "set "]).unwrap_or(part);
        let (name, text) = outside(p, &[" with ", " to "])?;
        let name = prefix(name, &["the ", "my "]).unwrap_or(name);
        let label = suffix(name, &[" field", " box"]).unwrap_or(name);
        if prefix(part, &["set "]).is_some()
            && name == label
            && prefix(label, &["cell ", "field "]).is_none()
            && !fuyacontrol::known_field(label)
        {
            return None;
        }
        Some((label, text))
    }
}

const ASSIGN: &[&str] = &[
    "填入", "填写", "填为", "填上", "填成", "改成", "改为", "写入", "写成", "补成",
];

/// A Chinese voice transcript often contains no commas. Find a complete
/// next label before the next assignment verb, never inside quoted data.
/// Prefer 所在城市 over 城市. Preserve every byte in the values.
fn next_zh(part: &str) -> Option<(&str, Option<&str>)> {
    let Some((_, first)) = outside(part, ASSIGN) else {
        return Some((part, None));
    };
    let Some((before, _)) = outside(first, ASSIGN) else {
        return Some((part, None));
    };
    let full = &part[..part.len() - first.len() + before.len()];
    let mut found = None;
    for (i, _) in before.char_indices().rev().take(10) {
        let label = &before[i..];
        if fuyacontrol::known_field(label) && !label.trim().is_empty() {
            found = Some(label);
        }
    }
    let label = found?;
    let left = full.strip_suffix(label)?.trim_end();
    let key = suffix(left, &["再把", "再将", "把", "将", "再"])
        .unwrap_or(left)
        .trim_end();
    if key.is_empty()
        || key.ends_with(['不', '别', '勿'])
        || [
            "不要",
            "不用",
            "不必",
            "无需",
            "不能",
            "不想",
            "不许",
            "不要再",
            "别再",
        ]
        .iter()
        .any(|w| key.ends_with(w))
    {
        return None;
    }
    let rest = &part[full.len() - label.len()..];
    Some((key, Some(rest)))
}

fn next_en(part: &str, reverse: bool) -> Option<(&str, Option<&str>)> {
    let Some((one, rest)) = outside(part, &[" and then ", " and ", " then "]) else {
        return Some((part, None));
    };
    if reverse {
        return Some((one.trim(), Some(rest)));
    }
    // A conjunction in a value (Arts and Sciences) isn't a new field.
    // A second assignment must have a complete label and its own verb.
    if outside(rest, &[" with ", " to "]).is_none() {
        return Some((part, None));
    }
    let (label, _) = en_pair(rest, false)?;
    if !fuyacontrol::known_field(label)
        && prefix(rest, &["fill ", "set ", "field ", "cell "]).is_none()
    {
        return None;
    }
    Some((one.trim(), Some(rest)))
}

fn field_name(name: &str) -> &str {
    let name = name.trim().trim_end_matches(['。', '.', '！', '!', ' ']);
    let name = name.trim_end_matches(['里', '中']);
    let name = prefix(name, &["我的", "在"]).unwrap_or(name);
    let name = suffix(name, &["帮我", "帮忙", "就"]).unwrap_or(name);
    let name = suffix(
        name,
        &["输入框", "那一栏", "这一栏", "这一格", "一栏", "这栏"],
    )
    .unwrap_or(name);
    name.strip_suffix('栏')
        .filter(|s| fuyacontrol::known_field(s))
        .unwrap_or(name)
}

fn zh_pair(part: &str, pair: bool) -> Option<(&str, &str)> {
    let (name, text) = if let Some(rest) = prefix(part, &["录入"]) {
        let (k, v) = rest.split_at(rest.find(['「', '“', '‘', '"', '《'])?);
        let v = v.trim_end_matches(['。', '.', ' ']);
        if !fuyacontrol::known_field(k) || literal(v) == v {
            return None;
        }
        (k, v)
    } else if let Some((v, k)) = outside(part, &["填到", "填进", "写到", "写进"]) {
        if v.contains(['把', '将'])
            || v.starts_with(['按', '从', '用'])
            || k.ends_with(['表', '单'])
        {
            return None;
        }
        (k, v)
    } else if let Some((k, v)) = outside(part, ASSIGN) {
        let offset = part.len() - v.len();
        if !pair && part[..offset].ends_with("写成") && !fuyacontrol::known_field(k) {
            return None;
        }
        let value = if fuyacontrol::field::inside_word(&part[..offset], v) {
            part.get(offset.checked_sub('上'.len_utf8())?..)?
        } else {
            v
        };
        (k, value)
    } else if let Some((k, v)) = outside(
        part,
        &["输入框里输入", "输入框中输入", "输入框输入", "输入"],
    ) {
        if v.starts_with('框') || k.is_empty() {
            return None;
        }
        (k, v)
    } else {
        let (k, v) = outside(part, &["写个", "写", "填"])?;
        // In isolation 写 may request composition. Only a quoted literal
        // or a code with an explicit field is a complete short assignment.
        let quoted = v.trim_start().starts_with(['「', '“', '‘', '"', '《']);
        if !pair && !quoted && !v.trim_start().starts_with(|c: char| c.is_ascii_digit()) {
            return None;
        }
        if !pair && !fuyacontrol::known_field(field_name(k)) {
            return None;
        }
        (k, v)
    };
    let name = field_name(name);
    if [
        "不",
        "勿",
        "别",
        "自己",
        "如何",
        "怎么",
        "为什么",
        "点击",
        "先等",
        "再说",
        "发送",
        "只看",
        "之后",
        "然后",
        "内容",
        "以后",
        "再来",
        "帮我",
        "把",
        "将",
        "填写",
        "的值",
        "提交",
        "说完",
    ]
    .iter()
    .any(|p| name.contains(p))
    {
        return None;
    }
    Some((name, text))
}

pub(super) fn fields(s: &str, ctx: &Context) -> Option<Command> {
    let mut parts = segments(s)?;
    let worksheet = workbook::clause(parts.first()?);
    if worksheet.is_some() {
        parts.remove(0);
    }
    let first = parts.first()?;
    let reverse = prefix(first, &["put ", "enter "]).is_some();
    let en = reverse || prefix(first, &["fill ", "set "]).is_some();
    if (ctx.has_attachments || !ctx.tables.is_empty())
        && (reverse || ["填到", "填进", "写到"].iter().any(|p| s.contains(p)))
    {
        return None;
    }
    let pair = parts.len() > 1
        && parts
            .iter()
            .all(|s| s.contains(['填', '写']) || s.contains("输入"));
    if !en
        && ((!s.contains(['填', '写', '改', '补']) && !s.contains("输入") && !s.contains("录入"))
            || (ctx.quote_lens.is_some() || ctx.todo_lens.is_some()) && !s.contains('填'))
    {
        return None;
    }
    let mut fields = vec![];
    let mut sheet = worksheet.is_some();
    for p in parts {
        let mut rest = Some(p);
        while let Some(current) = rest.take() {
            if fields.len() >= 24 {
                return None;
            }
            let mut part = prefix(
                current,
                &[
                    "先在",
                    "先把",
                    "先将",
                    "再在",
                    "把",
                    "将",
                    "再把",
                    "再将",
                    "再",
                    "and then ",
                    "and ",
                    "then ",
                ],
            )
            .unwrap_or(current)
            .trim();
            (part, rest) = if en {
                next_en(part, reverse)?
            } else {
                next_zh(part)?
            };
            let (name, raw) = if en {
                en_pair(part, reverse)?
            } else {
                zh_pair(part, pair)?
            };
            let name = name.trim();
            if name.is_empty() || name.chars().count() > 40 {
                return None;
            }
            let name = if let Some(cell) = prefix(name, &["cell ", "单元格"]) {
                sheet = true;
                cell
            } else {
                prefix(name, &["field "]).unwrap_or(name)
            };
            let label = label(name)?;
            let low = label.to_ascii_lowercase();
            if [".xlsx", ".csv", ".tsv", "工作表", " and ", " then "]
                .iter()
                .any(|token| low.contains(token))
                || worksheet.is_some() && !workbook::address(&label)
            {
                return None;
            }
            let text = value(raw)?.to_string();
            fields.push(FieldValue { label, text });
        }
    }
    (!fields.is_empty()).then_some(Command::Fill {
        fields,
        sheet,
        worksheet,
    })
}

/// "My surname is … . Enter it." Preserve the original span, including
/// script, punctuation, spaces and leading zeros. Without the second,
/// affirmative clause a declaration never grants permission to type.
pub(crate) fn declared(text: &str, ctx: &Context) -> Option<crate::Turn> {
    use crate::{Parse, Scope, Turn};
    if ctx.has_attachments || !ctx.tables.is_empty() || text.len() > 2048 {
        return None;
    }
    let s = text.trim_end_matches(['。', '.', '！', '!', ' ']);
    let (fact, action) = outside(s, &[". ", "。", "，", ", ", "；", "; "])?;
    let action = action.trim();
    let action = prefix(action, &["please ", "请帮我", "请你", "帮我", "帮忙", "请"])
        .unwrap_or(action)
        .trim();
    let (action, named) =
        if let Some(name) = action.strip_prefix("填一下").filter(|s| !s.is_empty()) {
            ("填一下", Some(name.trim()))
        } else {
            (action, None)
        };
    if !matches!(
        action.to_ascii_lowercase().as_str(),
        "填上"
            | "写上去"
            | "填进去"
            | "填一下"
            | "照填"
            | "照着填"
            | "原样填上"
            | "填入表单"
            | "enter it"
            | "enter it exactly"
            | "enter that"
            | "fill that in"
            | "fill that in for me"
            | "fill it in"
            | "fill it in for me"
            | "put it in the form"
            | "put that in the form"
            | "add it to the form"
            | "add that to the form"
            | "add that to the application"
            | "add it to the application"
    ) {
        return None;
    }
    let fact = prefix(fact, &["我的", "my "]).unwrap_or(fact);
    let (name, raw) = if let Some(rest) = fact.strip_prefix("我叫") {
        ("姓名", rest)
    } else if let Some((value, name)) = fact.strip_prefix('在').and_then(|s| outside(s, &["这个"]))
    {
        named?;
        (name, value)
    } else {
        let (left, right) = outside(fact, &[" is ", "是"])?;
        if !fuyacontrol::known_field(left)
            && fuyacontrol::known_field(right)
            && left
                .trim_start()
                .starts_with(|c: char| c.is_ascii_digit() || "「“‘".contains(c))
        {
            (right, left)
        } else {
            (left, right)
        }
    };
    let name = name.trim();
    if named.is_some_and(|expected| expected != name) || !fuyacontrol::known_field(name) {
        return None;
    }
    let original = raw.trim();
    let value = value(original)?;
    if value.len() > 1024 || value.chars().any(char::is_control) {
        return None;
    }
    if value == original {
        let low = value.to_ascii_lowercase();
        if low.split_ascii_whitespace().any(|word| {
            matches!(
                word,
                "unknown"
                    | "blank"
                    | "broken"
                    | "missing"
                    | "this"
                    | "that"
                    | "not"
                    | "old"
                    | "wrong"
                    | "incorrect"
                    | "forgotten"
                    | "later"
                    | "but"
                    | "actually"
                    | "instead"
                    | "maybe"
                    | "unsure"
                    | "see"
                    | "above"
                    | "redacted"
                    | "unavailable"
                    | "probably"
                    | "and"
                    | "or"
                    | "please"
            )
        }) || [
            "没有", "上面", "多少", "什么", "哪个", "不", "这个", "那个", "还是", "或者", "也许",
            "可能", "忘了", "填写", "错了", "待定", "空白", "刚才",
        ]
        .iter()
        .any(|word| value.contains(word))
            || matches!(low.as_str(), "n/a" | "none" | "null" | "tbd")
        {
            return None;
        }
    }
    let entry = FieldValue {
        label: name.to_owned(),
        text: value.to_owned(),
    };
    Some(Turn {
        scope: Scope::Form,
        body: text.to_owned(),
        form: None,
        answer: None,
        parsed: Parse {
            commands: vec![Command::Fill {
                fields: vec![entry],
                sheet: false,
                worksheet: None,
            }],
            unresolved: vec![],
        },
    })
}
