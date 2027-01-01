//! A whole-utterance grammar for naming report inputs. Match a literal
//! attachment name before attempting to interpret conjunctions inside it.
//! Scope is an ordered list of slots in the current snapshot, never a path.
use super::{by_owner, by_price, cut, normalized};
use crate::{Command, Context};
use fuyaevidence::{GroupBy, QuoteLens, SortKey, TodoLens};

const TASKS: &[&str] = &[
    "action items",
    "meeting action items",
    "meeting tasks",
    "tasks",
    "todos",
    "to-dos",
];
const QUOTES: &[&str] = &[
    "supplier quotes",
    "vendor quotes",
    "quotes",
    "quotations",
    "prices",
    "bids",
];

#[derive(Clone, Copy)]
enum Kind {
    Quotes,
    Tasks,
}

/// Returns None for ordinary commands such as "extract tasks from the notes".
/// An invalid explicit list is represented by one empty ReportInputs only.
/// This prevents a permissive grammar from silently widening it to all files.
pub(super) fn parse(text: &str, ctx: &Context) -> Option<Vec<Command>> {
    if ctx.documents.is_empty() || text.len() > 4096 {
        return None;
    }
    let phrase = normalized(text.trim_end_matches(['.', '!', '。', '！']));
    let s = cut(&phrase, &["please ", "请帮我", "帮我", "请"])
        .unwrap_or(&phrase)
        .trim_start();
    let (kind, body, zh) =
        if let Some(p) = cut(s, &["extract ", "list ", "collect ", "combine ", "gather "]) {
            let p = p.strip_prefix("the ").unwrap_or(p);
            (
                Kind::Tasks,
                cut(cut(p, TASKS)?, &[" from ", " in "])?,
                false,
            )
        } else if let Some(p) = cut(s, &["compare ", "rank "]) {
            let p = p.strip_prefix("the ").unwrap_or(p);
            (
                Kind::Quotes,
                cut(cut(p, QUOTES)?, &[" from ", " in ", " for "])?,
                false,
            )
        } else if let Some(p) = cut(s, &["只从", "从"]) {
            if ![
                "提取待办",
                "提取行动项",
                "整理待办",
                "整理行动项",
                "提取会议待办",
            ]
            .iter()
            .any(|v| p.contains(v))
            {
                return None;
            }
            (Kind::Tasks, p.trim(), true)
        } else {
            let p = cut(s, &["对比", "比较", "核对"])?;
            if !p.contains("的报价") {
                return None;
            }
            (Kind::Quotes, p.trim(), true)
        };
    let body = cut(body, &["only ", "仅"]).unwrap_or(body).trim_start();
    if zh
        && [
            "附件",
            "这些",
            "这几",
            "选中",
            "所有",
            "全部",
            "会议记录",
            "当前",
            "所选",
        ]
        .iter()
        .any(|p| body.starts_with(p))
        && !body.contains(['.', '「', '《', '“', '"'])
    {
        return None;
    }
    let no_match = || {
        vec![Command::ReportInputs {
            indices: Vec::new(),
        }]
    };
    if ctx.documents.len() > 128 || ctx.documents.iter().any(|n| n.len() > 1024) {
        return Some(no_match());
    }
    let labels: Vec<_> = ctx.documents.iter().map(|n| normalized(n)).collect();
    Some(list(body, kind, zh, &labels).unwrap_or_else(no_match))
}

fn list(mut body: &str, kind: Kind, zh: bool, labels: &[String]) -> Option<Vec<Command>> {
    let mut indices = Vec::new();
    let rest = loop {
        let (i, tail) = label(body, labels)?;
        if indices.contains(&i) {
            return None;
        }
        indices.push(i);
        let next = tail.trim_start();
        if zh {
            if let Some(rest) = cut(next, &["和", "与", "及", "跟", "以及", "、", ",", "，"])
            {
                body = rest.trim_start();
                continue;
            }
            break match kind {
                Kind::Tasks => {
                    let rest = cut(next, &["里面", "中", "里"])
                        .unwrap_or(next)
                        .trim_start();
                    cut(
                        rest,
                        &[
                            "提取待办事项",
                            "提取待办",
                            "提取行动项",
                            "整理待办",
                            "整理行动项",
                            "提取会议待办",
                        ],
                    )?
                }
                Kind::Quotes => next.strip_prefix("的报价")?,
            };
        }
        if !tail.is_empty() && !tail.starts_with([' ', ',']) {
            return None;
        }
        let part = next.trim_start_matches(',').trim_start();
        if part.is_empty()
            || [
                "by ",
                "group by ",
                "grouped by ",
                "rank by ",
                "sort by ",
                "sorted by ",
                "and group by ",
                "and sort by ",
            ]
            .iter()
            .any(|k| part.starts_with(k))
        {
            if !next.is_empty() && part.is_empty() {
                return None;
            }
            break part;
        }
        let separated = cut(part, &["and ", "& ", "plus ", "versus ", "vs "]);
        if separated.is_none() && !next.starts_with(',') {
            return None;
        }
        body = separated.unwrap_or(part);
    };
    report(kind, zh, rest, Some(indices))
}

fn report(kind: Kind, zh: bool, rest: &str, indices: Option<Vec<usize>>) -> Option<Vec<Command>> {
    let rest = rest.trim_start_matches(['，', ',', ' ']);
    let mut out = Vec::new();
    if let Some(indices) = indices {
        out.push(Command::ReportInputs { indices });
    }
    match kind {
        Kind::Quotes => {
            out.push(Command::Quotes);
            if !rest.is_empty() {
                if zh {
                    let sort = match rest.trim_end_matches("排序").trim_end_matches('排') {
                        r if lowest_total(r) => SortKey::Landed,
                        "按到手价" | "按含税到手价" | "按总价" => SortKey::Landed,
                        "按货款" => SortKey::Goods,
                        "按单价" => SortKey::UnitPrice,
                        "按运费" => SortKey::Shipping,
                        _ => return None,
                    };
                    out.push(Command::QuoteLens {
                        lens: QuoteLens {
                            sort,
                            ..Default::default()
                        },
                    });
                } else {
                    out.push(by_price(rest, QuoteLens::default())?);
                }
            }
        }
        Kind::Tasks => {
            out.push(Command::Todos);
            if !rest.is_empty() {
                if zh {
                    let group = match rest
                        .trim_end_matches("分组")
                        .trim_end_matches("排序")
                        .trim_end_matches('排')
                    {
                        "按负责人" | "按人" => GroupBy::Owner,
                        "按日期" | "按截止日期" | "按截止时间" => GroupBy::Due,
                        "按会议" => GroupBy::Meeting,
                        _ => return None,
                    };
                    out.push(Command::TodoLens {
                        lens: TodoLens {
                            group,
                            ..Default::default()
                        },
                    });
                } else {
                    out.push(by_owner(rest, TodoLens::default())?);
                }
            }
        }
    }
    Some(out)
}

fn label<'a>(s: &'a str, labels: &[String]) -> Option<(usize, &'a str)> {
    let pair = [
        ('「', '」'),
        ('《', '》'),
        ('“', '”'),
        ('"', '"'),
        ('\'', '\''),
    ]
    .into_iter()
    .find(|(left, _)| s.starts_with(*left));
    let s = if let Some((left, _)) = pair {
        s.strip_prefix(left)?
    } else {
        s
    };
    let mut matched = None;
    let mut longest = 0;
    for (i, name) in labels.iter().enumerate() {
        let stem = name.rsplit_once('.').map_or("", |(a, _)| a);
        for alias in [name.as_str(), stem] {
            if alias.is_empty() || alias.len() < longest {
                continue;
            }
            let Some(tail) = s.strip_prefix(alias) else {
                continue;
            };
            let tail = if let Some((_, right)) = pair {
                let Some(t) = tail.strip_prefix(right) else {
                    continue;
                };
                t
            } else {
                tail
            };
            matched = if longest == alias.len() {
                None
            } else {
                Some((i, tail))
            };
            longest = alias.len();
        }
    }
    matched
}

fn lowest_total(s: &str) -> bool {
    let s = s.strip_prefix("告诉我").unwrap_or(s);
    let Some(s) = cut(s, &["哪家供应商的", "哪家的", "哪家"]) else {
        return false;
    };
    cut(
        s,
        &[
            "含税价格加上运费",
            "含税价加运费",
            "含运费的总价",
            "含税到手价",
            "到手价",
        ],
    )
    .is_some_and(|tail| matches!(tail, "以后最便宜" | "后最便宜" | "最便宜" | "最低"))
}

#[derive(Clone, Copy, PartialEq)]
enum Group {
    Both,
    All,
}

/// An explicit group overrides a narrower selection carried over from the
/// previous turn. "Both" never widens to three or more attachments. With
/// no inputs yet, Finder import gets to resolve the whole utterance again.
pub(super) fn group(text: &str, ctx: &Context) -> Option<Vec<Command>> {
    if text.len() > 1024 {
        return None;
    }
    let phrase = normalized(text.trim_end_matches(['.', '!', '。', '！']));
    let s = cut(&phrase, &["please ", "请帮我", "帮我", "请"])
        .unwrap_or(&phrase)
        .trim_start();
    let (kind, zh, group, rest) = if let Some(s) = cut(s, &["比较", "对比", "核对"]) {
        let (g, p) = zh_group(s)?;
        let rest = cut(p, &["供应商报价", "报价单", "报价", "价格"])?;
        (Kind::Quotes, true, g, rest)
    } else if let Some(s) = s.strip_prefix('从') {
        let (g, p) = zh_group(s)?;
        let rest = cut(
            p,
            &[
                "提取会议待办",
                "提取待办",
                "提取行动项",
                "整理待办",
                "整理行动项",
            ],
        )?;
        (Kind::Tasks, true, g, rest)
    } else {
        let (kind, p, nouns) = if let Some(p) = cut(s, &["compare ", "rank "]) {
            (Kind::Quotes, p, QUOTES)
        } else {
            (
                Kind::Tasks,
                cut(s, &["extract ", "list ", "collect ", "combine ", "gather "])?,
                TASKS,
            )
        };
        let p = p.strip_prefix("the ").unwrap_or(p);
        let (g, rest) = if let Some((g, p)) = en_group(p) {
            let p = p.strip_prefix("the ").unwrap_or(p);
            (g, cut(p, nouns)?)
        } else {
            let (g, p) = en_group(cut(cut(p, nouns)?, &[" from ", " in ", " for "])?)?;
            (
                g,
                cut(p, &["attachments", "files", "documents", "spreadsheets"])?,
            )
        };
        if !rest.is_empty() && !rest.starts_with([',', ' ']) {
            return None;
        }
        (kind, false, g, rest)
    };
    let reject = || vec![Command::ReportInputs { indices: vec![] }];
    if ctx.documents.len() > 128
        || (group == Group::Both && !ctx.documents.is_empty() && ctx.documents.len() != 2)
    {
        return Some(reject());
    }
    let indices = (!ctx.documents.is_empty()).then(|| (0..ctx.documents.len()).collect());
    Some(report(kind, zh, rest, indices).unwrap_or_else(reject))
}

fn en_group(s: &str) -> Option<(Group, &str)> {
    if let Some(tail) = cut(s, &["both ", "these two ", "the two "]) {
        Some((Group::Both, tail))
    } else {
        Some((Group::All, s.strip_prefix("all ")?))
    }
}

fn zh_group(s: &str) -> Option<(Group, &str)> {
    let (g, rest) = if let Some(r) = cut(s, &["这两个", "这两份", "这两张", "两份", "两个", "两张"])
    {
        (Group::Both, r)
    } else {
        (Group::All, cut(s, &["全部", "所有"])?)
    };
    let rest = cut(rest, &["文件", "附件", "材料", "表格", "文档"]).unwrap_or(rest);
    Some((
        g,
        cut(rest, &["里面的", "中的", "里的", "的", "里面", "中", "里"]).unwrap_or(rest),
    ))
}
