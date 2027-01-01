//! 在屏幕上画。常见的图形不等模型，说完就落笔；改颜色、大小、位置指的是上一笔。
//!
//! 只认整句。多出半句别的意思，就整句交给模型，绝不画一半做一半。

use crate::{Command, Context};

const COLORS: [(&str, &str); 26] = [
    ("红色", "red"),
    ("粉红色", "pink"),
    ("粉色", "pink"),
    ("橙色", "orange"),
    ("橘色", "orange"),
    ("黄色", "yellow"),
    ("金色", "yellow"),
    ("绿色", "green"),
    ("蓝色", "blue"),
    ("天蓝色", "cyan"),
    ("青色", "cyan"),
    ("紫色", "purple"),
    ("红", "red"),
    ("粉", "pink"),
    ("黄", "yellow"),
    ("绿", "green"),
    ("蓝", "blue"),
    ("紫", "purple"),
    ("red", "red"),
    ("pink", "pink"),
    ("orange", "orange"),
    ("yellow", "yellow"),
    ("green", "green"),
    ("blue", "blue"),
    ("purple", "purple"),
    ("cyan", "cyan"),
];

const SHAPES: [(&str, &str); 32] = [
    ("大爱心", "heart"),
    ("爱心", "heart"),
    ("心形", "heart"),
    ("桃心", "heart"),
    ("心", "heart"),
    ("五角星", "star"),
    ("小星星", "star"),
    ("星星", "star"),
    ("星", "star"),
    ("圆圈", "circle"),
    ("圆形", "circle"),
    ("圈", "circle"),
    ("圆", "circle"),
    ("方框", "box"),
    ("矩形", "box"),
    ("长方形", "box"),
    ("正方形", "box"),
    ("方块", "box"),
    ("箭头", "arrow"),
    ("对勾", "check"),
    ("对号", "check"),
    ("勾", "check"),
    ("叉号", "cross"),
    ("叉", "cross"),
    ("heart", "heart"),
    ("star", "star"),
    ("circle", "circle"),
    ("rectangle", "box"),
    ("box", "box"),
    ("arrow", "arrow"),
    ("check mark", "check"),
    ("cross", "cross"),
];

fn eat<'a>(s: &'a str, list: &[&str]) -> (&'a str, bool) {
    for p in list {
        if let Some(rest) = s.strip_prefix(p) {
            return (rest.trim_start(), true);
        }
    }
    (s, false)
}

fn drop_tail<'a>(mut s: &'a str, list: &[&str]) -> &'a str {
    for _ in 0..4 {
        let before = s;
        s = s.trim_end_matches(['。', '.', '！', '!', '~', '～', ' ', '，', ',']);
        for p in list {
            s = s.strip_suffix(p).unwrap_or(s);
        }
        if s == before {
            break;
        }
    }
    s
}

fn color(s: &str) -> Option<&'static str> {
    let s = s.strip_suffix('的').unwrap_or(s).trim();
    COLORS.iter().find(|(n, _)| *n == s).map(|(_, c)| *c)
}

const PLACE: [&str; 11] = [
    "在我的屏幕上",
    "在屏幕中央",
    "在屏幕中间",
    "在屏幕正中间",
    "在屏幕上面",
    "在屏幕上",
    "在桌面上",
    "往屏幕上",
    "屏幕上",
    "on the screen",
    "on my screen",
];

fn shape(s: &str) -> Option<Command> {
    let (s, _) = eat(s, &["再", "也", "就"]);
    let (s, _) = eat(s, &["给我", "帮我", "替我"]);
    let (s, drew) = eat(
        s,
        &[
            "画一个",
            "画一颗",
            "画一条",
            "画一支",
            "画两个",
            "画个",
            "画颗",
            "画条",
            "画上",
            "画出",
            "画下",
            "画",
            "draw me a ",
            "draw an ",
            "draw a ",
            "draw ",
        ],
    );
    if !drew || s.is_empty() {
        return None;
    }
    let mut s = drop_tail(
        s,
        &[
            "吧",
            "呗",
            "给我看看",
            "给我看",
            "给我",
            "看看",
            "在屏幕上",
            "在屏幕中央",
            "在屏幕中间",
            "on the screen",
            "on my screen",
            "please",
        ],
    );
    let (mut tint, mut size) = (None, 100_u16);
    for _ in 0..4 {
        let was = s;
        let (rest, _) = eat(s, &["一个", "一颗", "个", "颗", "的"]);
        s = rest;
        let (rest, big) = eat(
            s,
            &[
                "大大的",
                "很大的",
                "超大的",
                "巨大的",
                "大的",
                "big ",
                "large ",
            ],
        );
        if big {
            (s, size) = (rest, 150);
        }
        let (rest, small) = eat(s, &["小小的", "很小的", "小的", "small ", "little "]);
        if small {
            (s, size) = (rest, 60);
        }
        if let Some((n, c)) = COLORS.iter().filter(|(n, _)| s.starts_with(n)).max_by_key(|(n, _)| n.len())
            // 「红心」读作红色的心；单个「红」后面必须还有图形。
            && s.len() > n.len()
        {
            (s, tint) = (s[n.len()..].trim_start(), Some(*c));
        }
        if s == was {
            break;
        }
    }
    if let Some(rest) = s
        .strip_prefix('大')
        .filter(|r| SHAPES.iter().any(|(n, _)| n == r))
    {
        (s, size) = (rest, 150);
    }
    if let Some(rest) = s
        .strip_prefix('小')
        .filter(|r| SHAPES.iter().any(|(n, _)| n == r))
    {
        (s, size) = (rest, 60);
    }
    let (_, shape) = SHAPES.iter().find(|(n, _)| *n == s)?;
    Some(Command::Sketch {
        shape: (*shape).into(),
        color: tint.map(Into::into),
        text: None,
        size,
    })
}

/// 「在屏幕上写」必须说明写在屏幕上；要它自己想内容的，交给模型。
fn words(s: &str) -> Option<Command> {
    let (s, wrote) = eat(s, &["写上", "写下", "写出", "写个", "写", "write "]);
    let s = drop_tail(
        s,
        &["吧", "on the screen", "on my screen", "给我看看", "给我看"],
    );
    if !wrote || s.is_empty() {
        return None;
    }
    let quoted = [('「', '」'), ('“', '”'), ('"', '"'), ('『', '』')]
        .iter()
        .find_map(|(a, b)| s.strip_prefix(*a)?.strip_suffix(*b));
    let text = match quoted {
        Some(q)
            if !q.is_empty() && q.chars().count() <= 60 && !q.contains(['「', '」', '“', '”']) =>
        {
            q
        }
        Some(_) => return None,
        None => {
            let open = [
                "一",
                "几",
                "段",
                "首",
                "关于",
                "你的",
                "你自己",
                "自我",
                "刚才",
                "上面",
                "它",
                "他",
                "她",
                "这",
                "那",
                "a ",
                "an ",
                "the ",
                "some ",
                "my ",
                "your ",
            ];
            let asks = [
                "介绍", "诗", "故事", "总结", "答案", "结果", "什么", "哪", "怎么", "然后", "并",
                "再", "，", ",", "。", "；", "？", "?", " and ", " then ", "「", "“", "\"",
            ];
            if s.chars().count() > 14
                || open.iter().any(|p| s.starts_with(p))
                || asks.iter().any(|p| s.contains(p))
            {
                return None;
            }
            s
        }
    };
    Some(Command::Sketch {
        shape: "text".into(),
        color: None,
        text: Some(text.into()),
        size: 100,
    })
}

/// 改上一笔。屏幕上没有画的时候，这些话指的是别的东西，一概不认。
fn change(s: &str) -> Option<Command> {
    let s = drop_tail(s, &["吧", "呗", "好了", "please"]);
    let things = [
        "它",
        "这个",
        "那个",
        "刚才那个",
        "刚才的",
        "刚刚那个",
        "这幅画",
        "那幅画",
        "画的",
        "画",
        "刚才画的",
        "爱心",
        "星星",
        "箭头",
        "圆圈",
        "圈",
        "字",
        "那个爱心",
        "这个爱心",
        "这颗心",
        "颜色",
        "它的颜色",
        "爱心的颜色",
    ];
    let (rest, held) = eat(s, &["把", "将"]);
    let mut body = rest;
    let mut named = false;
    if let Some(t) = things
        .iter()
        .filter(|t| rest.starts_with(**t))
        .max_by_key(|t| t.len())
    {
        body = rest[t.len()..].trim_start();
        named = true;
    }
    if held && !named {
        return None;
    }
    let make = |color: Option<&str>, scale: u16, dx: i16, dy: i16| {
        Some(Command::Restyle {
            color: color.map(Into::into),
            scale,
            dx,
            dy,
        })
    };
    let (rest, turned) = eat(
        body,
        &[
            "改成",
            "换成",
            "变成",
            "改为",
            "换为",
            "涂成",
            "make it ",
            "change it to ",
            "turn it ",
        ],
    );
    if turned {
        if let Some(c) = color(rest) {
            return make(Some(c), 100, 0, 0);
        }
        return match rest {
            "bigger" | "larger" => make(None, 135, 0, 0),
            "smaller" => make(None, 74, 0, 0),
            _ => None,
        };
    }
    let (rest, _) = eat(body, &["再", "稍微", "画", "变", "弄", "调"]);
    let (rest, _) = eat(rest, &["再", "稍微", "得"]);
    match rest {
        "大一点" | "大点" | "大一些" | "大些" | "更大" => return make(None, 135, 0, 0),
        "小一点" | "小点" | "小一些" | "小些" | "更小" => return make(None, 74, 0, 0),
        "大很多" | "大一倍" => return make(None, 200, 0, 0),
        // 单说「放大」是放大窗口内容，必须点名是画。
        "放大" | "放大一点" if named => return make(None, 135, 0, 0),
        "缩小" | "缩小一点" if named => return make(None, 74, 0, 0),
        _ => {}
    }
    let (rest, _) = eat(
        rest,
        &["往", "向", "朝", "移到", "挪到", "move it ", "move "],
    );
    let way = [
        ("左", (-1, 0)),
        ("右", (1, 0)),
        ("上", (0, -1)),
        ("下", (0, 1)),
        ("left", (-1, 0)),
        ("right", (1, 0)),
        ("up", (0, -1)),
        ("down", (0, 1)),
    ];
    for (n, (x, y)) in way {
        if let Some(tail) = rest.strip_prefix(n)
            && [
                "移",
                "挪",
                "移一点",
                "挪一点",
                "移一些",
                "挪一些",
                "移动",
                "移动一点",
                "一点",
                "边移一点",
                "边挪一点",
                "a bit",
                " a bit",
            ]
            .contains(&tail)
        {
            return make(None, 100, x * 120, y * 120);
        }
    }
    None
}

fn erase(s: &str, just: bool) -> Option<Command> {
    let s = drop_tail(s, &["吧", "了吧", "please"]);
    if just && ["撤销", "撤回", "撤销刚才的", "undo", "undo that"].contains(&s) {
        return Some(Command::EraseSketch { all: false });
    }
    if [
        "清屏",
        "擦干净",
        "把屏幕擦干净",
        "把屏幕清干净",
        "全部擦掉",
        "全擦掉",
        "都擦掉",
        "把画都擦掉",
        "把画全擦掉",
        "把屏幕上的画都擦掉",
        "把屏幕上的画擦掉",
        "把画擦掉",
        "清除画",
        "erase everything",
        "clear the drawing",
        "clear the screen",
    ]
    .contains(&s)
    {
        return Some(Command::EraseSketch { all: true });
    }
    [
        "擦掉",
        "擦了",
        "擦掉它",
        "把它擦掉",
        "把它擦了",
        "把这个擦掉",
        "把刚才的擦掉",
        "把刚才画的擦掉",
        "把爱心擦掉",
        "擦掉爱心",
        "把字擦掉",
        "擦掉这个",
        "erase it",
        "erase that",
    ]
    .contains(&s)
    .then_some(Command::EraseSketch { all: false })
}

pub fn read(text: &str, context: &Context) -> Option<Command> {
    let lower = text.trim().to_lowercase();
    if lower.chars().count() > 90 {
        return None;
    }
    if context.drawing
        && let Some(c) = erase(&lower, context.sketched).or_else(|| change(&lower))
    {
        return Some(c);
    }
    let (s, placed) = eat(&lower, &PLACE);
    let (s, _) = eat(s, &["给我", "帮我", "替我", "，", ","]);
    if let Some(c) = shape(s) {
        return Some(c);
    }
    let ends = lower.ends_with("on the screen") || lower.ends_with("on my screen");
    if !placed && !ends {
        return None;
    }
    // 写出来的字保留原来的大小写。
    words(s).map(|c| match c {
        Command::Sketch {
            shape,
            color,
            text: Some(t),
            size,
        } => {
            let kept = text
                .to_lowercase()
                .find(&t)
                .and_then(|i| text.get(i..i + t.len()))
                .filter(|k| k.to_lowercase() == t)
                .map_or(t.clone(), Into::into);
            Command::Sketch {
                shape,
                color,
                text: Some(kept),
                size,
            }
        }
        other => other,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn go(s: &str, drawing: bool) -> Option<Command> {
        read(
            s,
            &Context {
                drawing,
                sketched: drawing,
                ..Context::default()
            },
        )
    }
    fn sketch(shape: &str, color: Option<&str>, size: u16) -> Option<Command> {
        Some(Command::Sketch {
            shape: shape.into(),
            color: color.map(Into::into),
            text: None,
            size,
        })
    }

    #[test]
    fn common_shapes_are_drawn_without_a_model() {
        for (line, want) in [
            ("画一个爱心", sketch("heart", None, 100)),
            ("在屏幕上画爱心", sketch("heart", None, 100)),
            (
                "在屏幕上给我画个大大的红色爱心吧。",
                sketch("heart", Some("red"), 150),
            ),
            ("画一个蓝色的大爱心", sketch("heart", Some("blue"), 150)),
            ("画颗小星星", sketch("star", None, 60)),
            ("画个红心", sketch("heart", Some("red"), 100)),
            ("画一个粉红色的心", sketch("heart", Some("pink"), 100)),
            (
                "draw a big red heart on the screen",
                sketch("heart", Some("red"), 150),
            ),
        ] {
            assert_eq!(go(line, false), want, "{line}");
        }
    }

    #[test]
    fn anything_more_than_one_shape_goes_to_the_model() {
        for line in [
            "画一只猫",
            "画爱心然后打开备忘录",
            "在备忘录里画一个爱心",
            "画",
            "画一个爱心送给妈妈的卡片",
            "在屏幕上写一段自我介绍",
            "在屏幕上写一首诗",
            "写你好",
            "在屏幕上写下周五的总结",
            "画重点",
            "画出重点",
        ] {
            assert_eq!(go(line, false), None, "{line}");
        }
    }

    #[test]
    fn short_words_go_straight_to_the_screen() {
        for (line, want) in [
            ("在屏幕上写你好", "你好"),
            ("在屏幕上写「Hello FuYao」", "Hello FuYao"),
            ("write Hello on the screen", "Hello"),
        ] {
            assert_eq!(
                go(line, false),
                Some(Command::Sketch {
                    shape: "text".into(),
                    color: None,
                    text: Some(want.into()),
                    size: 100
                }),
                "{line}"
            );
        }
    }

    #[test]
    fn changes_need_something_on_screen() {
        for (line, want) in [
            (
                "把它改成蓝色",
                Command::Restyle {
                    color: Some("blue".into()),
                    scale: 100,
                    dx: 0,
                    dy: 0,
                },
            ),
            (
                "改成绿色的。",
                Command::Restyle {
                    color: Some("green".into()),
                    scale: 100,
                    dx: 0,
                    dy: 0,
                },
            ),
            (
                "再大一点",
                Command::Restyle {
                    color: None,
                    scale: 135,
                    dx: 0,
                    dy: 0,
                },
            ),
            (
                "把爱心缩小一点",
                Command::Restyle {
                    color: None,
                    scale: 74,
                    dx: 0,
                    dy: 0,
                },
            ),
            (
                "往左移一点",
                Command::Restyle {
                    color: None,
                    scale: 100,
                    dx: -120,
                    dy: 0,
                },
            ),
            ("擦掉", Command::EraseSketch { all: false }),
            ("撤销", Command::EraseSketch { all: false }),
            ("都擦掉吧", Command::EraseSketch { all: true }),
        ] {
            assert_eq!(go(line, true), Some(want), "{line}");
            assert_eq!(go(line, false), None, "{line}");
        }
        for line in [
            "放大",
            "把标题改成蓝色",
            "把它改成会议纪要",
            "往下滚",
            "撤销发送",
            "把文件擦掉",
        ] {
            assert_eq!(go(line, true), None, "{line}");
        }
    }
}
