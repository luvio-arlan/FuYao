//! 学会的做法。一件事由模型带着做成一次，每一步都核实过，就编成本机的做法；
//! 下次说同类的话直接照做，不联网、不等模型。
//!
//! 泛化只来自原话：动作里出现过的、原话里也出现过的词，才会变成可替换的空位。
//! 对不上、有歧义、或者话里多了别的意思，一律当作没学过，交回给模型。

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::scene::Look;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Move {
    pub verb: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<Look>,
    #[serde(default)]
    pub params: BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Part {
    Lit(String),
    /// 任意一段话。
    Any(usize),
    /// 必须是本机装了的应用。
    App(usize),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Habit {
    pub id: String,
    pub example: String,
    parts: Vec<Part>,
    pub moves: Vec<Move>,
    #[serde(default)]
    pub wins: u32,
    #[serde(default)]
    pub losses: u32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Habits {
    list: Vec<Habit>,
    #[serde(default)]
    next: u32,
}

/// 出现在空位里就说明话里还有别的事，不能整段塞进去。
const TURNS: [&str; 22] = [
    "然后", "接着", "并且", "同时", "之后", "以后", "再把", "再给", "再去", "顺便", "，", "。",
    "；", ",", ";", "、", "不要", "别", "除了", "如果", "\n", "？",
];

fn hole(i: usize) -> String {
    format!("\u{2}{i}\u{3}")
}

fn tidy(s: &str) -> String {
    let mut t = s
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase();
    loop {
        let before = t.len();
        for p in ["请", "麻烦", "帮我", "给我把", "你", "扶摇"] {
            if let Some(r) = t.strip_prefix(p) {
                t = r.trim_start_matches(['，', ',', ' ']).to_owned();
            }
        }
        for p in ["一下", "吧", "谢谢", "。", "！", "!", ".", " "] {
            if let Some(r) = t.strip_suffix(p) {
                t = r.to_owned();
            }
        }
        if t.len() == before {
            return t;
        }
    }
}

fn unescape(s: &str) -> String {
    let (b, mut out, mut i) = (s.as_bytes(), Vec::new(), 0);
    while let Some(&c) = b.get(i) {
        let hex = s
            .get(i + 1..i + 3)
            .and_then(|h| u8::from_str_radix(h, 16).ok());
        match (c, hex) {
            (b'%', Some(h)) => {
                out.push(h);
                i += 3;
                continue;
            }
            (b'+', _) => out.push(b' '),
            _ => out.push(c),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn escape(s: &str) -> String {
    s.bytes().fold(String::new(), |mut o, b| {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            o.push(char::from(b));
        } else {
            o.push_str(&format!("%{b:02X}"));
        }
        o
    })
}

impl Habits {
    pub fn list(&self) -> &[Habit] {
        &self.list
    }

    pub fn forget(&mut self, id: &str) {
        self.list.retain(|h| h.id != id);
    }

    /// 照做的结果。连着失败两次就忘掉，免得一直做错。
    pub fn score(&mut self, id: &str, ok: bool) {
        if let Some(h) = self.list.iter_mut().find(|h| h.id == id) {
            if ok {
                h.wins += 1;
                h.losses = 0;
            } else {
                h.losses += 1;
            }
        }
        self.list.retain(|h| h.losses < 2);
    }

    /// 从一次做成的经过里学。学不了就返回 `None`，不勉强。
    pub fn learn(&mut self, said: &str, moves: &[Move]) -> Option<Habit> {
        let line = tidy(said);
        if moves.is_empty() || moves.len() > 12 || line.chars().count() > 80 {
            return None;
        }
        // 收集候选：(原文, 是否应用名)。
        let mut words: Vec<(String, bool)> = Vec::new();
        for m in moves {
            if !matches!(
                m.verb.as_str(),
                "open_app"
                    | "quit_app"
                    | "launch_url"
                    | "click"
                    | "type"
                    | "press_key"
                    | "scroll"
                    | "invoke_menu"
                    | "arrange_window"
            ) {
                return None;
            }
            // 拖到哪里、滚哪一块，下次多半不在原处。
            if ["onto_name", "to_x", "x"]
                .iter()
                .any(|k| m.params.contains_key(*k))
            {
                return None;
            }
            if matches!(m.verb.as_str(), "click")
                && m.look.as_ref().is_none_or(|l| l.label.is_empty())
            {
                return None;
            }
            if let Some(t) = m.params.get("text") {
                let t = t.to_lowercase();
                if line.contains(&t) {
                    words.push((t, false));
                } else if t.chars().count() > 12 {
                    // 模型现写的长文字，换个场合多半不对。
                    return None;
                }
            }
            if let Some(a) = m
                .params
                .get("app")
                .map(|a| a.to_lowercase())
                .filter(|a| line.contains(a.as_str()))
            {
                words.push((a, true));
            }
            // 按钮和菜单是动作本身，不能替换；列表里的一行、一段文字才是「对谁做」。
            if let Some(l) = m.look.as_ref().filter(|l| {
                matches!(
                    l.role.as_str(),
                    "AXRow" | "AXCell" | "AXStaticText" | "AXLink" | "AXOutlineRow"
                )
            }) {
                let l = l.label.to_lowercase();
                if line.contains(&l) {
                    words.push((l, false));
                }
            }
            if let Some(q) = m.params.get("url").and_then(|u| u.split_once('?')) {
                for v in
                    q.1.split('&')
                        .filter_map(|kv| kv.split_once('='))
                        .map(|(_, v)| unescape(v).to_lowercase())
                {
                    if line.contains(&v) {
                        words.push((v, false));
                    }
                }
            }
        }
        words.retain(|(w, _)| w.chars().count() >= 2);
        words.sort_by_key(|(w, app)| (std::cmp::Reverse(w.chars().count()), !*app));
        words.dedup();

        let mut parts = vec![Part::Lit(line.clone())];
        let mut fill: Vec<String> = Vec::new();
        for (w, app) in words {
            if fill.contains(&w) {
                continue;
            }
            let at = parts
                .iter()
                .position(|p| matches!(p, Part::Lit(l) if l.contains(&w)));
            let Some(at) = at else { continue };
            let Some(Part::Lit(l)) = parts.get(at).cloned() else {
                continue;
            };
            // 同一个词在原话里出现两次，分不清指哪一个。
            if line.matches(&w).count() != 1 {
                return None;
            }
            let (a, b) = l.split_once(&w)?;
            let slot = if app {
                Part::App(fill.len())
            } else {
                Part::Any(fill.len())
            };
            let new = [Part::Lit(a.to_owned()), slot, Part::Lit(b.to_owned())];
            parts.splice(
                at..=at,
                new.into_iter()
                    .filter(|p| !matches!(p, Part::Lit(l) if l.is_empty())),
            );
            fill.push(w);
        }
        let clash = parts
            .windows(2)
            .any(|w| !w.iter().any(|p| matches!(p, Part::Lit(_))));
        if clash || firm(&parts) < 2 {
            return None;
        }

        let put = |s: &str| {
            let low = s.to_lowercase();
            fill.iter()
                .position(|w| *w == low)
                .map_or_else(|| s.to_owned(), hole)
        };
        let moves: Vec<Move> = moves
            .iter()
            .map(|m| {
                let mut m = m.clone();
                for (k, v) in &mut m.params {
                    if k == "url" {
                        if let Some((base, q)) = v.clone().split_once('?') {
                            let q: Vec<String> = q
                                .split('&')
                                .map(|kv| {
                                    kv.split_once('=').map_or_else(
                                        || kv.to_owned(),
                                        |(k, v)| {
                                            let plain = unescape(v);
                                            let p = put(&plain);
                                            if p == plain {
                                                format!("{k}={v}")
                                            } else {
                                                format!("{k}={p}")
                                            }
                                        },
                                    )
                                })
                                .collect();
                            *v = format!("{base}?{}", q.join("&"));
                        }
                    } else {
                        *v = put(v);
                    }
                }
                if let Some(l) = &mut m.look
                    && !matches!(l.role.as_str(), "AXButton" | "AXMenuItem" | "AXMenuButton")
                {
                    l.label = put(&l.label);
                }
                m
            })
            .collect();

        self.list.retain(|h| h.parts != parts);
        self.next += 1;
        let h = Habit {
            id: format!("h{}", self.next),
            example: said.trim().to_owned(),
            parts,
            moves,
            wins: 0,
            losses: 0,
        };
        self.list.push(h.clone());
        // 只留最常用的，表不会越用越慢。
        if self.list.len() > 200 {
            self.list.sort_by_key(|h| std::cmp::Reverse(h.wins));
            self.list.truncate(200);
        }
        Some(h)
    }

    /// 这句话学过吗？返回填好空位的动作。
    pub fn recall(&self, said: &str, apps: &[String]) -> Option<(Habit, Vec<Move>)> {
        let line = tidy(said);
        let mut best: Option<(usize, &Habit, Vec<String>)> = None;
        let mut tie = false;
        for h in &self.list {
            let Some(got) = fit(&h.parts, &line, &h.example, apps) else {
                continue;
            };
            let s = firm(&h.parts);
            match &best {
                Some((b, ..)) if *b > s => {}
                Some((b, other, _)) if *b == s && other.moves != h.moves => tie = true,
                _ => (best, tie) = (Some((s, h, got)), false),
            }
        }
        let (_, h, got) = best.filter(|_| !tie)?;
        let mut moves = h.moves.clone();
        for m in &mut moves {
            for (i, g) in got.iter().enumerate() {
                for (k, v) in &mut m.params {
                    *v = v.replace(&hole(i), &if k == "url" { escape(g) } else { g.clone() });
                }
                if let Some(l) = &mut m.look {
                    l.label = l.label.replace(&hole(i), g);
                }
            }
        }
        Some((h.clone(), moves))
    }
}

fn firm(parts: &[Part]) -> usize {
    parts
        .iter()
        .map(|p| {
            if let Part::Lit(l) = p {
                l.chars().filter(|c| c.is_alphanumeric()).count()
            } else {
                0
            }
        })
        .sum()
}

/// 逐段对齐。字面部分必须一字不差。
fn fit(parts: &[Part], line: &str, example: &str, apps: &[String]) -> Option<Vec<String>> {
    let mut got = vec![String::new(); parts.iter().filter(|p| !matches!(p, Part::Lit(_))).count()];
    let mut rest = line;
    let mut open: Option<&Part> = None;
    for p in parts.iter().chain([&Part::Lit(String::new())]) {
        let Part::Lit(l) = p else {
            open = Some(p);
            continue;
        };
        let text = match open.take() {
            None => {
                rest = rest.strip_prefix(l.as_str())?;
                continue;
            }
            Some(slot) => {
                let at = if l.is_empty() {
                    rest.len()
                } else {
                    rest.find(l.as_str())?
                };
                let t = rest.get(..at)?;
                rest = rest.get(at + l.len()..)?;
                (slot, t.trim())
            }
        };
        let (slot, t) = text;
        let extra = TURNS.iter().any(|w| t.contains(w) && !example.contains(w));
        if t.is_empty() || t.chars().count() > 60 || extra {
            return None;
        }
        match slot {
            Part::App(i) => {
                *got.get_mut(*i)? = apps.iter().find(|a| a.to_lowercase() == t)?.clone()
            }
            Part::Any(i) => *got.get_mut(*i)? = t.to_owned(),
            Part::Lit(_) => {}
        }
    }
    rest.is_empty().then_some(got)
}
