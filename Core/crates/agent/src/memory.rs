//! 对话记忆。协议里的往来会因为换模式、出错、本机直接做完而另起一段，
//! 用户说过的话却不该跟着忘掉。这里只留最近几轮的梗概，开口时补一次。
//!
//! 换了收件的模型、改了脱敏设置或开始新任务时整份丢弃，不带给新的收件人。

use std::collections::VecDeque;

/// 记最近几轮。再早的事，用户自己也会重新说清楚。
const KEEP: usize = 8;

#[derive(Debug, Clone, Default)]
struct Past {
    said: String,
    did: Vec<String>,
    reply: String,
    /// 已经在当前这段对话里，不必再讲一遍。
    told: bool,
}

#[derive(Debug, Clone, Default)]
pub(crate) struct Memory {
    list: VecDeque<Past>,
}

fn clip(s: &str, n: usize) -> String {
    let one = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if one.chars().count() <= n {
        return one;
    }
    one.chars().take(n).chain(['…']).collect()
}

impl Memory {
    pub fn push(&mut self, said: &str, did: &[String], reply: &str, told: bool) {
        let said = clip(said, 240);
        if said.is_empty() {
            return;
        }
        self.list.push_back(Past {
            said,
            did: did.iter().take(6).map(|d| clip(d, 60)).collect(),
            reply: clip(reply, 400),
            told,
        });
        while self.list.len() > KEEP {
            self.list.pop_front();
        }
    }

    /// 另起一段对话：里面的事都要重新讲。
    pub fn untell(&mut self) {
        for p in &mut self.list {
            p.told = false;
        }
    }

    pub fn clear(&mut self) {
        self.list.clear();
    }

    /// 还没讲过的部分，从旧到新。讲过一次就记下，不重复占篇幅。
    pub fn recap(&mut self, english: bool, opening: bool) -> Option<String> {
        let mut out = String::new();
        for p in self.list.iter_mut().filter(|p| !p.told) {
            p.told = true;
            if english {
                out.push_str(&format!("- User: {}", p.said));
                if !p.did.is_empty() {
                    out.push_str(&format!(" | Done: {}", p.did.join("; ")));
                }
                if !p.reply.is_empty() {
                    out.push_str(&format!(" | You replied: {}", p.reply));
                }
            } else {
                out.push_str(&format!("- 用户：{}", p.said));
                if !p.did.is_empty() {
                    out.push_str(&format!("｜做了：{}", p.did.join("；")));
                }
                if !p.reply.is_empty() {
                    out.push_str(&format!("｜你答：{}", p.reply));
                }
            }
            out.push('\n');
        }
        if out.is_empty() {
            return None;
        }
        let head = match (english, opening) {
            (true, true) => {
                "Earlier in this conversation (context only, already handled, do not repeat):"
            }
            (true, false) => "Since your last turn, handled on this Mac (context only):",
            (false, true) => "前情（从旧到新，都已处理过，只用来理解指代，不要重做）：",
            (false, false) => "你上次回答之后，本机又处理了（只用来理解指代）：",
        };
        Some(format!("{head}\n{out}"))
    }
}
