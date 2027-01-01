//! The desktop has one entry point. Choose the least capability needed for
//! this utterance **before** interpreting text as a command or opening an app.
//! Only literal user input reaches this boundary. Model text never re-enters it.

use crate::{Command, Context, Parse, parse};
use serde::{Deserialize, Serialize};

mod repair;
mod walkthrough;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Scope {
    #[default]
    Auto,
    Form,
    Ask,
    Guide,
    Web,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Turn {
    pub scope: Scope,
    pub body: String,
    pub parsed: Parse,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub form: Option<crate::FormPlan>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub answer: Option<String>,
}

impl Turn {
    pub(crate) fn read_only(scope: Scope, body: &str) -> Self {
        Self {
            scope,
            body: body.to_owned(),
            form: None,
            answer: None,
            parsed: Parse {
                commands: vec![],
                unresolved: vec![body.to_owned()],
            },
        }
    }
    fn point(body: &str, label: String) -> Self {
        Self {
            scope: Scope::Guide,
            body: body.to_owned(),
            form: None,
            answer: None,
            parsed: Parse {
                commands: vec![Command::Point { label }],
                unresolved: vec![],
            },
        }
    }
}

fn strip<'a>(s: &'a str, prefixes: &[&str]) -> Option<&'a str> {
    prefixes.iter().find_map(|p| {
        let (start, tail) = s.split_at_checked(p.len())?;
        start
            .eq_ignore_ascii_case(p)
            .then(|| tail.trim_start_matches(|c: char| c.is_whitespace() || "，,:：".contains(c)))
    })
}

fn addressed(s: &str) -> &str {
    let mut s = s.trim();
    for _ in 0..4 {
        if s.starts_with("请问") {
            break;
        }
        let Some(rest) = strip(
            s,
            &[
                "扶摇",
                "FuYao, ",
                "FuYao ",
                "请你",
                "麻烦你",
                "麻烦",
                "请",
                "帮我",
                "please ",
                "could you ",
                "can you ",
            ],
        ) else {
            break;
        };
        if rest.is_empty() {
            break;
        }
        s = rest;
    }
    s
}

const WEB: &[&str] = &[
    "联网搜索",
    "联网查一下",
    "联网查查",
    "上网搜一下",
    "上网查一下",
    "联网问答",
    "联网查",
    "联网搜",
    "搜索网页",
    "在网上搜一下",
    "在网上查一下",
    "上网搜索",
    "上网查",
    "上网搜",
    "search the web for ",
    "web search for ",
    "web search ",
    "look up online ",
    "search online for ",
    "look online for ",
    "web:",
    "/web ",
];

const ASK: &[&str] = &[
    "只回答",
    "只问问题",
    "只问",
    "只想问问",
    "我想问一下",
    "问一下",
    "问个问题",
    "请问",
    "仅回答",
    "不要操作，只回答",
    "ask only ",
    "ask:",
    "ask ",
    "just answer ",
    "?",
    "？",
];
const GUIDE: &[&str] = &[
    "只指引",
    "只指路",
    "指引我",
    "引导我",
    "指导我",
    "告诉我应该在哪",
    "告诉我该点",
    "告诉我在哪里",
    "带我一步步",
    "给我指一下",
    "指给我看怎么",
    "帮我找一下按钮",
    "在哪里点",
    "怎么点",
    "请在屏幕上标",
    "在屏幕上标",
    "walk me through ",
    "show me where to ",
    "show me where ",
    "show me which ",
    "tell me where to ",
    "help me find the button",
    "which control ",
    "教我怎么",
    "教我如何",
    "教我",
    "带我操作",
    "告诉我怎么",
    "告诉我如何",
    "怎么才能",
    "怎样才能",
    "怎么在",
    "如何在",
    "演示一下",
    "指给我看看",
    "我该点哪",
    "我应该点哪",
    "guide me",
    "guide:",
    "show me how to ",
    "show me how ",
    "teach me to ",
    "teach me how to ",
    "how do i ",
    "how can i ",
    "where do i ",
];
const ON_SCREEN: &[&str] = &[
    "这个窗口",
    "这个页面",
    "这个按钮",
    "这个表单",
    "这一步",
    "这个界面",
    "这个报错",
    "这里",
    "屏幕上",
    "我选中",
    "当前窗口",
    "this screen",
    "this window",
    "this page",
    "this form",
    "this button",
    "this error",
    "my screen",
    "the selected",
];

fn asks_for_blanks(text: &str) -> bool {
    let text = text.trim_end_matches([' ', '.', '?', '!', '！', '。', '？']);
    let blank = [
        "空白",
        "空单元格",
        "空着",
        "没填",
        "未填",
        "漏填",
        "blank fields",
        "empty fields",
        "blank cells",
        "empty cells",
        "missing fields",
        "missing values",
        "missing cells",
        "blank columns",
        "for blanks",
        "for empty cells",
    ]
    .iter()
    .any(|s| text.contains(s));
    let inspect = [
        "先看",
        "先只看",
        "只看",
        "看看",
        "查看",
        "找出",
        "检查",
        "先检查",
        "先查",
        "查一下",
        "列出",
        "模板里",
        "还有哪些",
        "哪些",
        "inspect ",
        "check ",
        "find ",
        "list ",
        "show ",
        "what ",
        "where ",
        "which ",
        "are there ",
    ]
    .iter()
    .any(|p| text.starts_with(p));
    blank
        && inspect
        && ![
            "删除",
            "然后",
            "顺便",
            "发送",
            "覆盖",
            "发给",
            "填入",
            "并填",
            " and send",
            " and fill",
            " then ",
            "delete ",
            "remove ",
            "clear ",
            " in this window",
            "on screen",
            "窗口",
            "网页",
        ]
        .iter()
        .any(|p| text.contains(p))
}

fn inspecting_file(text: &str) -> bool {
    let points_to_file = [
        "附件",
        "模板",
        "这份表",
        "工作簿",
        "工作表",
        "电子表格",
        "template",
        "workbook",
        "spreadsheet",
        "attached",
        "attachment",
        ".xlsx",
        ".csv",
        ".tsv",
    ]
    .iter()
    .any(|s| text.contains(s));
    points_to_file
        && strip(
            text,
            &[
                "先只看",
                "先看",
                "只看",
                "先检查",
                "先分析",
                "先只读取",
                "仅读取",
                "只读取",
                "看看",
                "inspect ",
                "read only ",
                "only read ",
                "first read ",
                "only inspect ",
                "review only ",
                "analyze only ",
            ],
        )
        .is_some()
}

/// When a restrictive clause cannot be proved to qualify an exact form
/// edit, keep it read-only. Do not give an unresolved suffix to an actuator.
fn limit_actions(lower: &str) -> bool {
    let verbs = [
        "点", "执行", "操作", "填", "发", "输入", "保存", "删", "链接", "打开", "改", "动", "提交",
        "按", "写", "关闭", "上传", "发布",
    ];
    for prefix in [
        "不要", "不用", "别", "先不", "请勿", "切勿", "勿", "禁止", "无需", "不准",
    ] {
        for (index, _) in lower.match_indices(prefix) {
            if prefix == "别" && lower[..index].ends_with(['分', '特', '辨', '识']) {
                continue;
            }
            // 「勿忘我」这类词里的勿不是限制；单独的「勿」只认句子开头。
            if prefix == "勿"
                && !lower[..index].trim_end().is_empty()
                && !lower[..index]
                    .trim_end()
                    .ends_with([',', '，', '。', '.', ';', '；'])
            {
                continue;
            }
            let rest = lower[index + prefix.len()..].trim_start();
            if verbs.iter().any(|v| rest.starts_with(v)) {
                return true;
            }
        }
    }
    lower
        .split_whitespace()
        .collect::<Vec<_>>()
        .windows(2)
        .any(|words| {
            matches!(
                words[0].trim_start_matches(['.', ',', ';']),
                "don't" | "don’t" | "not" | "never"
            ) && matches!(
                words[1].trim_end_matches(['.', ',', ';', '!']),
                "enter"
                    | "fill"
                    | "click"
                    | "send"
                    | "submit"
                    | "press"
                    | "publish"
                    | "delete"
                    | "type"
                    | "save"
                    | "change"
                    | "open"
                    | "upload"
                    | "edit"
                    | "write"
            )
        })
}

pub fn resolve(text: &str, context: &Context, previous: Scope) -> Turn {
    let turn = route(text, context, previous);
    crate::control::constrain(text, context, turn)
}

fn route(text: &str, context: &Context, previous: Scope) -> Turn {
    let original = text.trim();
    let s = addressed(original);
    let lower = s.to_ascii_lowercase();
    // Dictation and quoted values are opaque data. Do not scan them for
    // mode changes, even if the value contains a question or a URL.
    let literal = strip(
        s,
        &["输入", "打字", "填入", "type ", "dictate ", "insert text "],
    )
    .is_some_and(|r| !r.is_empty() && !r.starts_with('框'));
    if !literal {
        if let Some(command) = crate::sketch::read(s, context) {
            return Turn {
                scope: Scope::Auto,
                body: s.to_owned(),
                form: None,
                answer: None,
                parsed: Parse {
                    commands: vec![command],
                    unresolved: vec![],
                },
            };
        }
        if let Some(command) = repair::correction(&lower) {
            return Turn {
                scope: Scope::Auto,
                body: s.to_owned(),
                form: None,
                answer: None,
                parsed: Parse {
                    commands: vec![command],
                    unresolved: vec![],
                },
            };
        }
        if crate::control::asks_model(&lower) {
            return Turn {
                scope: Scope::Auto,
                body: s.to_owned(),
                form: None,
                answer: None,
                parsed: Parse {
                    commands: vec![Command::Guide {
                        mode: crate::Guide::ModelInfo,
                    }],
                    unresolved: vec![],
                },
            };
        }
        if let Some(q) = strip(s, &["请问", "想请问", "请教一下", "could you tell me "])
            && !q.is_empty()
            && (ON_SCREEN.iter().any(|p| q.to_ascii_lowercase().contains(p))
                || ["按钮", "输入框", "界面", "控件", "button", "field"]
                    .iter()
                    .any(|p| q.to_ascii_lowercase().contains(p)))
        {
            let short = parse(q, context);
            if let [Command::Point { label }] = short.commands.as_slice()
                && short.unresolved.is_empty()
            {
                return Turn::point(s, label.clone());
            }
            return Turn::read_only(Scope::Guide, s);
        }
        if let Some(value) =
            crate::calculate::answer(strip(s, ASK).unwrap_or(s).to_ascii_lowercase().as_str())
        {
            return Turn {
                scope: Scope::Ask,
                body: s.to_owned(),
                form: None,
                answer: Some(value),
                parsed: Parse {
                    commands: Vec::new(),
                    unresolved: Vec::new(),
                },
            };
        }
        if let Some(body) = strip(s, ASK) {
            return Turn::read_only(Scope::Ask, body);
        }
        if let Some(body) = strip(s, WEB) {
            return Turn::read_only(Scope::Web, body);
        }
        if let Some(body) = strip(s, &["查一下", "查一查", "查查", "look up "])
            && !body.is_empty()
            && ![
                "我", "这", "当前", "附件", "文件", "本地", "窗口", "my ", "this ", "the file",
            ]
            .iter()
            .any(|p| body.to_ascii_lowercase().starts_with(p))
        {
            return Turn::read_only(Scope::Web, body);
        }
        if let Some(turn) = walkthrough::resolve(s, context, previous) {
            return turn;
        }
        if let Some(body) = strip(s, GUIDE) {
            let body = body.trim_end_matches(['?', '？']);
            if let Some(turn) = crate::control::at_row(body, true) {
                return turn;
            }
            let short = parse(body, context);
            if let [Command::Click { label } | Command::Point { label }] = short.commands.as_slice()
                && short.unresolved.is_empty()
            {
                return Turn::point(s, label.clone());
            }
            return Turn::read_only(Scope::Guide, s);
        }
        if context
            .tables
            .iter()
            .any(|s| s.to_ascii_lowercase().ends_with(".xlsx"))
            && asks_for_blanks(&lower)
        {
            return Turn {
                scope: Scope::Ask,
                body: s.to_owned(),
                form: None,
                answer: None,
                parsed: Parse {
                    commands: vec![Command::Guide {
                        mode: crate::Guide::BlankCells,
                    }],
                    unresolved: vec![],
                },
            };
        }
        if context.has_attachments && inspecting_file(&lower) {
            return Turn::read_only(Scope::Ask, s);
        }
        if strip(s, &["show me "]).is_some() {
            if let Some(label) = crate::control::show_control(s) {
                return Turn::point(s, label);
            }
            let on_screen = ON_SCREEN.iter().any(|p| lower.contains(p))
                || [
                    " button",
                    " field",
                    " menu",
                    " toolbar",
                    " checkbox",
                    " switch",
                    " tab",
                    " icon",
                ]
                .iter()
                .any(|p| lower.contains(p));
            return Turn::read_only(if on_screen { Scope::Guide } else { Scope::Ask }, s);
        }
        if let Some(action) = crate::control::attached_match(s, &context.tables) {
            return Turn {
                scope: Scope::Auto,
                body: s.to_owned(),
                form: None,
                answer: None,
                parsed: Parse {
                    commands: vec![action],
                    unresolved: vec![],
                },
            };
        }
        if !context.has_attachments
            && context.tables.is_empty()
            && let Some(turn) = crate::control::at_row(s, false)
        {
            return turn;
        }
        if fuyacontrol::draft::limits(s).read_only {
            return Turn::read_only(Scope::Guide, s);
        }
        if let Some(turn) = crate::control::draft_only(s, context)
            .or_else(|| crate::control::missing_value(s, context))
            .or_else(|| crate::control::declared(s, context))
        {
            return turn;
        }
        if previous == Scope::Guide
            && [
                "下一步",
                "接下来呢",
                "然后呢",
                "再讲一下",
                "再说一遍",
                "继续指引",
                "我点了",
                "点完了",
                "接下来点哪",
                "还有呢",
                "下一步怎么做",
                "继续",
                "next",
                "what next",
                "next step",
                "what's next",
                "and then",
                "go on",
                "go ahead",
                "i clicked it",
                "done",
                "then what",
                "continue",
                "show me again",
                "repeat that",
            ]
            .iter()
            .any(|q| lower.trim_end_matches(['?', '？', '。', '.', '!', '！', ' ']) == *q)
        {
            return Turn::read_only(Scope::Guide, s);
        }
        let asks = strip(
            s,
            &[
                "为什么",
                "什么是",
                "解释一下",
                "是什么意思",
                "如何",
                "怎么",
                "怎样",
                "请解释",
                "怎么回事",
                "what ",
                "what's ",
                "which ",
                "why ",
                "why's ",
                "how ",
                "who ",
                "where ",
                "where's ",
                "能解释",
                "请教",
                "怎么回事",
                "为什么会",
                "哪里是",
                "when ",
                "explain ",
                "tell me about ",
                "is there ",
                "is it ",
                "do i ",
                "would it ",
                "does ",
            ],
        )
        .is_some()
            || lower.ends_with(['?', '？'])
            || lower
                .rsplit_once(['?', '？'])
                .is_some_and(|(question, tail)| {
                    !question.trim().is_empty()
                        && [
                            "use ",
                            "give ",
                            "reply ",
                            "answer ",
                            "respond ",
                            "in ",
                            "only ",
                            "请用",
                            "请简",
                            "请只",
                            "只需",
                            "直接说",
                            "说一下",
                            "只说",
                            "简短",
                            "用一句",
                            "只回答",
                        ]
                        .iter()
                        .any(|p| tail.trim_start().starts_with(p))
                })
            || lower.ends_with("是什么意思")
            || lower.ends_with("在哪里")
            || lower.ends_with("在哪儿")
            || lower.ends_with("在哪");
        let visible = fuyacontrol::draft::outside(&lower).unwrap_or_else(|| lower.clone());
        let blocked = limit_actions(&visible)
            || [
                "不要操作",
                "我自己点",
                "等我点",
                "等我自己",
                "让我自己",
                "不要动手",
                "先别动",
                "别替我",
                "别帮我点",
                "不要替我",
                "不要帮我点",
                "先别点",
                "不要动鼠标",
                "给我指路",
                "i'll click",
                "i will click",
                "let me click",
                "show me without",
                "don't do anything",
                "do not act",
                "do not press",
                "without pressing",
                "don't press",
                "don’t click",
                "don't type",
                "do not type",
                "don't change",
                "do not change",
                "don't operate",
                "do not operate",
                "wait for me",
                "别操作",
                "不要点",
                "别点它",
                "不要执行",
                "不需要执行",
                "只看不动",
                "do not click",
                "don't click",
                "don't do it",
                "without clicking",
                "don't take action",
                "do not submit",
                "don't submit",
                "不要提交",
                "别提交",
                "不提交",
                "don’t submit",
                "without submitting",
                "without publishing",
                "without sending",
                "do not send",
                "do not publish",
                "don’t send",
                "don't send",
                "don't publish",
                "don’t publish",
                "不要发送",
                "不要发布",
                "别发送",
                "别发布",
            ]
            .iter()
            .any(|p| visible.contains(p));
        if asks || blocked {
            let parsed = parse(s, context);
            if let [Command::Point { label }] = parsed.commands.as_slice()
                && parsed.unresolved.is_empty()
            {
                return Turn::point(s, label.clone());
            }
            let screen = blocked
                || ON_SCREEN.iter().any(|p| lower.contains(p))
                || [
                    "按钮",
                    "输入框",
                    "控件",
                    "点哪里",
                    "点哪个",
                    "点击",
                    "点击哪",
                    "点击什么",
                    "按哪个",
                    "哪里点",
                    "which button",
                    " button",
                    " field",
                    "where to click",
                ]
                .iter()
                .any(|p| lower.contains(p));
            return Turn::read_only(if screen { Scope::Guide } else { Scope::Ask }, s);
        }
        if matches!(previous, Scope::Ask | Scope::Guide | Scope::Web)
            && [
                "下一步",
                "接下来呢",
                "然后呢",
                "再讲一下",
                "继续讲",
                "再说一遍",
                "接着说",
                "再解释一下",
                "more details",
                "and then",
                "what next",
                "next step",
                "go on",
                "tell me more",
                "continue explaining",
            ]
            .iter()
            .any(|p| lower.starts_with(p))
        {
            let scope = if previous == Scope::Guide {
                Scope::Guide
            } else {
                Scope::Ask
            };
            return Turn::read_only(scope, s);
        }
    }
    let parsed = parse(original, context);
    let scope = if !parsed.commands.is_empty()
        && parsed
            .commands
            .iter()
            .all(|c| matches!(c, Command::Point { .. }))
    {
        Scope::Guide
    } else {
        Scope::Auto
    };
    Turn {
        scope,
        body: original.to_owned(),
        form: None,
        answer: None,
        parsed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plan(text: &str) -> Turn {
        resolve(text, &Context::default(), Scope::Auto)
    }

    #[test]
    fn teaching_never_clicks() {
        for input in [
            "教我怎么点击发送",
            "Show me how to click Send",
            "Where is the Send button?",
            "发送按钮在哪里？",
            "发送按钮在哪里 ？",
        ] {
            let t = plan(input);
            assert_eq!(t.scope, Scope::Guide, "{input}");
            assert!(
                matches!(t.parsed.commands.as_slice(), [Command::Point { .. }]),
                "{input}: {t:?}"
            );
        }
        for input in [
            "Don't submit the form",
            "别点它，告诉我怎么用",
            "怎么在这个窗口打开相册？",
            "guide me through a form",
        ] {
            let t = plan(input);
            assert_eq!(t.scope, Scope::Guide, "{input}");
            assert!(t.parsed.commands.is_empty());
        }
        assert!(matches!(
            plan("click Send").parsed.commands.as_slice(),
            [Command::Click { .. }]
        ));
    }

    #[test]
    fn questions_and_search_are_data_even_when_they_contain_commands() {
        for q in [
            "只回答 退出应用",
            "Ask: Click Send",
            "什么是自动填表",
            "请问为什么天空是蓝色的",
            "为什么天空是蓝色的",
            "What is a spreadsheet?",
        ] {
            let t = plan(q);
            assert_eq!(t.scope, Scope::Ask, "{q}");
            assert!(t.parsed.commands.is_empty());
        }
        for q in [
            "联网搜索 点击发送",
            "请帮我查一下点击发送",
            "Search the web for 点击发送",
        ] {
            let t = plan(q);
            assert_eq!(t.scope, Scope::Web);
            assert_eq!(t.body, "点击发送");
            assert!(t.parsed.commands.is_empty());
        }
        assert_ne!(plan("查一下我这个表格").scope, Scope::Web);
    }

    #[test]
    fn follow_up_is_read_only_but_a_fresh_command_works() {
        let ctx = Context::default();
        let t = resolve("下一步", &ctx, Scope::Guide);
        assert_eq!(t.scope, Scope::Guide);
        let t = resolve("点击保存", &ctx, Scope::Guide);
        assert_eq!(t.scope, Scope::Auto);
        assert!(matches!(
            t.parsed.commands.as_slice(),
            [Command::Click { .. }]
        ));
        let t = plan("Type Why don't you click Send?");
        assert_eq!(t.scope, Scope::Auto);
        assert!(
            matches!(t.parsed.commands.as_slice(), [Command::TypeText { text }] if text == "Why don't you click Send?")
        );
    }
}
