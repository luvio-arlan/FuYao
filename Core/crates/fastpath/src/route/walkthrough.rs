//! Named walkthroughs are a sequence of read-only points. They are never
//! passed to the general clause parser, including on a malformed sequence.
use super::{Scope, Turn, strip};
use crate::{Command, Context, Guide, Parse};

const EXPLICIT: &[&str] = &[
    "带我依次找到",
    "带我依次找",
    "带我依次看",
    "依次指给我看",
    "依次标出",
    "依次指出",
    "按顺序指给我看",
    "按顺序标出",
    "按顺序指出",
    "带我一步步找到",
    "一步步指给我看",
    "show me in order",
    "point out in order",
    "point to these in order",
    "guide me in order",
];
const INTRO: &[&str] = &[
    "show me where to click ",
    "show me where to find ",
    "show me where ",
    "walk me through ",
    "guide me through ",
    "show me ",
    "point to ",
    "指给我看",
    "指一下",
    "帮我找到",
    "带我找到",
];
const LIMIT: usize = 12;

pub(super) fn resolve(text: &str, context: &Context, previous: Scope) -> Option<Turn> {
    let text = text.trim_end_matches(['?', '？', '。', '.', '!', '！', ' ']);
    if previous == Scope::Guide && context.walking {
        let direction = match text.to_ascii_lowercase().as_str() {
            "下一步" | "下一个" | "继续" | "继续指引" | "我点了" | "点完了" | "往下" | "next"
            | "next step" | "continue" | "go on" | "i clicked it" | "done" => Some(Guide::WalkNext),
            "上一步" | "回上一步" | "上一个" | "返回上一步" | "back" | "previous" | "go back"
            | "previous step" => Some(Guide::WalkBack),
            "再指一次" | "再指一下" | "再说一遍" | "重复" | "重复这一步" | "show me again"
            | "repeat that" | "repeat" | "repeat this step" => Some(Guide::WalkRepeat),
            "结束指引"
            | "停止指引"
            | "结束引导"
            | "停止引导"
            | "stop guiding"
            | "end guide"
            | "end walkthrough"
            | "stop the walkthrough" => Some(Guide::WalkEnd),
            _ => None,
        };
        if let Some(mode) = direction {
            return Some(plan(text, vec![Command::Guide { mode }]));
        }
    }
    let explicit = strip(text, EXPLICIT);
    let body = explicit.or_else(|| strip(text, INTRO))?;
    if explicit.is_none() {
        let strong = body.contains('→')
            || body.contains("->")
            || body.contains("然后")
            || body.to_ascii_lowercase().contains("then ")
            || (body.starts_with(['“', '「', '"', '《']) && body.contains(['、', ',', '，']));
        if !strong {
            return None;
        }
        if text.to_ascii_lowercase().starts_with("walk me through ")
            && !body.starts_with(['“', '「', '"', '《'])
            && !body.contains('→')
        {
            return Some(Turn::read_only(Scope::Guide, text));
        }
    }
    Some(match targets(body) {
        Some(commands) => plan(text, commands),
        None => Turn::read_only(Scope::Guide, text),
    })
}

fn plan(body: &str, commands: Vec<Command>) -> Turn {
    Turn {
        scope: Scope::Guide,
        body: body.to_owned(),
        form: None,
        answer: None,
        parsed: Parse {
            commands,
            unresolved: vec![],
        },
    }
}

/// Consume a quoted name atomically, even if the visible label contains
/// punctuation. The unquoted shorthand accepts separators, never actions.
fn targets(mut rest: &str) -> Option<Vec<Command>> {
    let mut out = Vec::new();
    const JOIN: &[&str] = &[
        "，",
        ",",
        "、",
        "→",
        "->",
        "然后是",
        "然后",
        "接着是",
        "再找",
        "最后是",
        " and then ",
        " then ",
        " followed by ",
        " then:",
        " 再到",
    ];
    while !rest.is_empty() {
        if out.len() == LIMIT {
            return None;
        }
        let close = match rest.chars().next()? {
            '「' => Some('」'),
            '“' => Some('”'),
            '《' => Some('》'),
            '"' => Some('"'),
            _ => None,
        };
        let (name, tail) = if let Some(end) = close {
            let (label, suffix) = rest
                .get(rest.chars().next()?.len_utf8()..)?
                .split_once(end)?;
            (label, suffix.trim_start())
        } else {
            let ascii = rest.to_ascii_lowercase();
            let cut = JOIN
                .iter()
                .filter_map(|sep| ascii.find(sep))
                .min()
                .unwrap_or(rest.len());
            rest.split_at(cut)
        };
        let name = name.trim();
        if name.is_empty()
            || name.chars().count() > 72
            || name.contains(['\n', '\r', '「', '」', '“', '”', '"', '→'])
        {
            return None;
        }
        out.push(Command::Point {
            label: name.to_owned(),
        });
        if tail.is_empty() {
            break;
        }
        let tail = tail.trim_start();
        let mut after = strip(
            tail,
            &[
                "，",
                ",",
                "、",
                "→",
                "->",
                "然后是",
                "然后",
                "接着是",
                "再找",
                "最后是",
                "and then ",
                "then ",
                "followed by ",
                "then:",
                "再到",
                "和",
                "以及",
                "与",
                "and ",
            ],
        )?;
        if tail.starts_with([',', '，', '、']) {
            after = strip(
                after,
                &[
                    "然后是",
                    "然后",
                    "接着是",
                    "最后是",
                    "and then ",
                    "then ",
                    "and ",
                ],
            )
            .unwrap_or(after);
        }
        if after.is_empty() {
            return None;
        }
        rest = after;
    }
    (!out.is_empty()).then_some(out)
}
