//! Spoken selectors that name both a control and its record. An implicit
//! pronoun, partial exclusion or compound sentence never loses a qualifier.
use super::{Command, label, prefix, suffix};
use crate::{Parse, Scope, Turn};

fn name(text: &str) -> Option<String> {
    let label = label(text.trim())?;
    let low = label.to_ascii_lowercase();
    if low.contains([',', '，', '。', '！', '!', '\n', '/', '\\'])
        || [
            "这位",
            "那个",
            "某个",
            "这行",
            "这里",
            "那行",
            "和",
            "或者",
            "或",
            "别",
            "不",
            "并",
            "再",
            "然后",
            "不要",
            "先等",
            " and ",
            " or ",
            ". ",
            " then ",
            " without ",
            " not ",
            " don't ",
            " do not ",
            " don’t ",
            " except ",
        ]
        .iter()
        .any(|p| low.contains(p))
        || matches!(
            low.as_str(),
            "this"
                | "that"
                | "her"
                | "him"
                | "them"
                | "it"
                | "me"
                | "one"
                | "the other"
                | "the first"
                | "the last"
                | "这个"
                | "他"
                | "她"
        )
    {
        return None;
    }
    Some(label)
}

fn en(t: &str) -> Option<(&str, &str)> {
    let low = t.to_ascii_lowercase();
    for sep in [" in the row for ", " in row ", " in the ", " for "] {
        let Some(i) = low.find(sep) else {
            continue;
        };
        let title = t.get(..i)?;
        let tail = t.get(i + sep.len()..)?;
        let group = if sep == " in the " {
            suffix(tail, &[" row", " group"])?
        } else {
            tail
        };
        let title = prefix(title, &["the "]).unwrap_or(title);
        let title = suffix(title, &[" button", " link", " checkbox"]).unwrap_or(title);
        return Some((title, group));
    }
    None
}
fn zh(t: &str) -> Option<(&str, &str)> {
    for sep in [
        "那一行的",
        "那行的",
        "这一行的",
        "行里的",
        "行的",
        "组里的",
        "组的",
        "的",
    ] {
        let Some((group, title)) = t.rsplit_once(sep) else {
            continue;
        };
        let base = suffix(title, &["按钮", "链接", "复选框"]);
        if sep == "的" && base.is_none() {
            return None;
        }
        return Some((base.unwrap_or(title), group));
    }
    None
}

/// An explicit position is a table address, not the temporary number
/// painted above a control. Accept exactly one positive, complete ordinal.
fn position(s: &str) -> Option<u32> {
    let s = s.trim();
    let word = prefix(s, &["第"])
        .and_then(|t| suffix(t, &["行"]))
        .or_else(|| prefix(s, &["row number ", "row "]))
        .or_else(|| suffix(prefix(s, &["the "]).unwrap_or(s), &[" row"]))?
        .trim();
    if word.is_empty() || word.len() > 40 {
        return None;
    }
    let number = if word.bytes().all(|b| b.is_ascii_digit()) {
        word.parse().ok()?
    } else if word.is_ascii() {
        u32::from(super::ordinal(word)?)
    } else {
        u32::try_from(crate::num::chinese(word)?).ok()?
    };
    (number > 0).then_some(number)
}

fn table_row(text: &str, hint: bool) -> Option<Turn> {
    let t = text.trim_end_matches(['。', '.', '！', '!', ' ']);
    let q = t.trim_end_matches(['?', '？', ' ']);
    let visible = prefix(
        q,
        &[
            "where is ",
            "point to ",
            "point out ",
            "highlight ",
            "show me ",
            "标出",
            "指出",
            "给我指出",
            "圈出",
            "指给我看",
        ],
    )
    .or_else(|| suffix(q, &["在哪里", "在哪儿", "在哪"]));
    let point = hint || visible.is_some();
    let body = visible
        .or_else(|| {
            prefix(
                t,
                &[
                    "click on ",
                    "click ",
                    "tap ",
                    "select ",
                    "choose ",
                    "选中",
                    "选择",
                    "点击",
                    "点一下",
                    "点按",
                    "点",
                ],
            )
        })
        .or_else(|| hint.then_some(q))?;
    let number = position(body)?;
    Some(Turn {
        scope: if point { Scope::Guide } else { Scope::Auto },
        body: text.to_owned(),
        form: None,
        answer: None,
        parsed: Parse {
            commands: vec![Command::TableRow { number, point }],
            unresolved: vec![],
        },
    })
}

pub(crate) fn at_row(text: &str, hint: bool) -> Option<Turn> {
    let t = text.trim_end_matches(['。', '.', '！', '!', ' ']);
    if t.len() <= 180
        && let Some(turn) = table_row(t, hint)
    {
        return Some(turn);
    }
    if t.len() > 480 || t.contains(['?', '？', ';', '；']) {
        return None;
    }
    let direct = prefix(
        t,
        &[
            "click on ",
            "click ",
            "tap ",
            "点击",
            "点一下",
            "点按",
            "点",
        ],
    );
    let guide = prefix(
        t,
        &[
            "point out ",
            "point to ",
            "highlight ",
            "标出",
            "指出",
            "给我指出",
            "圈出",
        ],
    );
    let point = hint || guide.is_some();
    let (title, group) = if let Some(t) = guide.or(direct) {
        en(t).or_else(|| zh(t))?
    } else {
        // A contrast ("preview …, not …") names an exact record. Both
        // sides must be simple, distinct names. Never infer a file path.
        let (verb, group) = [
            ("preview ", "Preview"),
            ("expand ", "Expand"),
            ("collapse ", "Collapse"),
            ("预览", "预览"),
            ("展开", "展开"),
            ("收起", "收起"),
        ]
        .into_iter()
        .find_map(|(p, verb)| prefix(t, &[p]).map(|rest| (verb, rest)))?;
        let (include, exclude) = group
            .split_once(", not ")
            .or_else(|| group.split_once("，不是"))?;
        let exclude = name(exclude)?;
        if fuyacontrol::key(include) == fuyacontrol::key(&exclude) {
            return None;
        }
        (verb, include)
    };
    let label = name(title)?;
    let within = name(group)?;
    if fuyacontrol::key(&within).is_empty() || fuyacontrol::key(&label).is_empty() {
        return None;
    }
    Some(Turn {
        scope: if point { Scope::Guide } else { Scope::Auto },
        body: text.to_owned(),
        form: None,
        answer: None,
        parsed: Parse {
            commands: vec![Command::AtRow {
                label,
                within,
                point,
            }],
            unresolved: vec![],
        },
    })
}
