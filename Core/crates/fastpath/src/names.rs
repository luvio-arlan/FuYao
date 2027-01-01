//! 词表匹配：忽略空白与大小写，最长优先。

use crate::Context;

pub(crate) fn squash(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect()
}

pub(crate) struct Hit {
    pub id: String,
    pub name: String,
    pub len: usize,
    /// 还有更长的名字可能正在被说出来。
    pub growing: bool,
}

/// `s` 须已 squash。返回从开头起的最长应用名。
pub(crate) fn app_prefix(s: &str, ctx: &Context) -> Option<Hit> {
    let mut best: Option<Hit> = None;
    let mut growing = false;
    for app in &ctx.apps {
        for n in &app.names {
            let k = squash(n);
            if k.is_empty() {
                continue;
            }
            if s.starts_with(&k) {
                if best.as_ref().is_none_or(|b| k.len() > b.len) {
                    let name = app.names.first().unwrap_or(n).clone();
                    best = Some(Hit {
                        id: app.id.clone(),
                        name,
                        len: k.len(),
                        growing: false,
                    });
                }
            } else if k.starts_with(s) {
                growing = true;
            }
        }
    }
    best.map(|b| Hit { growing, ..b })
}

pub(crate) const CONNECTORS: [&str; 10] = [
    "还有",
    "以及",
    "再打开",
    "和",
    "跟",
    "与",
    "及",
    "、",
    "&",
    "and",
];

pub(crate) struct Listed {
    pub hits: Vec<(Hit, bool)>,
    pub unresolved: Vec<String>,
}

/// 「日历和备忘录」。名称先于连接词匹配，所以「和平精英」不会被拆开。
pub(crate) fn app_list(object: &str, ctx: &Context) -> Listed {
    let all = squash(object);
    let mut rest = all.as_str();
    let mut out = Listed {
        hits: vec![],
        unresolved: vec![],
    };
    while !rest.is_empty() {
        let hit = app_prefix(rest, ctx);
        let mut after = hit.as_ref().and_then(|h| rest.get(h.len..)).unwrap_or(rest);
        for suffix in ["这个应用", "应用", "软件", "app"] {
            if hit.is_some()
                && let Some(a) = after.strip_prefix(suffix)
            {
                after = a;
                break;
            }
        }
        let conn = CONNECTORS.iter().find_map(|c| after.strip_prefix(c));
        if let Some(h) = hit
            && (after.is_empty() || conn.is_some())
        {
            let settled = conn.is_some() && !h.growing;
            out.hits.push((h, settled));
            rest = conn.unwrap_or("");
            continue;
        }
        // 这一段不是纯粹的应用名（如「日历里的会议」），整段放弃，跳到下一个连接词。
        let next = CONNECTORS
            .iter()
            .filter_map(|c| {
                rest.char_indices()
                    .skip(1)
                    .find_map(|(i, _)| rest.get(i..)?.strip_prefix(c).map(|r| (i, r)))
            })
            .min_by_key(|(i, _)| *i);
        let (piece, tail) = next.map_or((rest, ""), |(i, r)| (rest.get(..i).unwrap_or(rest), r));
        out.unresolved.push(piece.to_owned());
        rest = tail;
    }
    out
}
