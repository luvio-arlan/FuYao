//! 外发脱敏往返。发出去之前把手机号、证件号这些换成代号；模型的回复落到本机时再换回来。
//! 云端能照样完成任务，却从没见过真实号码。

use std::collections::{BTreeMap, HashMap};

/// 代号前缀与给人看的名称。
const KINDS: [(&str, &str); 5] = [
    ("ID", "证件号"),
    ("CARD", "银行卡号"),
    ("PHONE", "手机号"),
    ("MAIL", "邮箱"),
    ("KEY", "密钥"),
];

#[derive(Debug, Clone, Default)]
pub struct Veil {
    real: HashMap<String, String>,
    code: HashMap<String, String>,
    count: BTreeMap<&'static str, u32>,
    held: String,
}

fn id_card(d: &str) -> bool {
    let b = d.as_bytes();
    if b.len() != 18 {
        return false;
    }
    const W: [u32; 17] = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2];
    let sum: u32 = b
        .iter()
        .zip(W)
        .map(|(c, w)| u32::from(c.wrapping_sub(b'0')) * w)
        .sum();
    let month = d
        .get(10..12)
        .and_then(|m| m.parse::<u32>().ok())
        .unwrap_or(0);
    let want = b"10X98765432".get((sum % 11) as usize).copied();
    (1..=12).contains(&month) && b.last().map(u8::to_ascii_uppercase) == want
}

fn luhn(d: &str) -> bool {
    let sum: u32 = d
        .bytes()
        .rev()
        .enumerate()
        .map(|(i, c)| {
            let n = u32::from(c.wrapping_sub(b'0'));
            if i % 2 == 0 {
                n
            } else if n > 4 {
                n * 2 - 9
            } else {
                n * 2
            }
        })
        .sum();
    (15..=19).contains(&d.len()) && sum.is_multiple_of(10) && !d.starts_with('0')
}

fn numeric_kind(run: &str) -> Option<&'static str> {
    let d: String = run.chars().filter(char::is_ascii_alphanumeric).collect();
    let digits = d.bytes().all(|b| b.is_ascii_digit());
    if id_card(&d) {
        return Some("ID");
    }
    let local = d.strip_prefix("86").filter(|r| r.len() == 11).unwrap_or(&d);
    let mobile = local.len() == 11
        && local.starts_with('1')
        && local
            .as_bytes()
            .get(1)
            .is_some_and(|b| (b'3'..=b'9').contains(b));
    if digits && mobile {
        return Some("PHONE");
    }
    (digits && luhn(&d)).then_some("CARD")
}

fn word_kind(w: &str) -> Option<&'static str> {
    if let Some((user, host)) = w.split_once('@') {
        let tld = host.rsplit('.').next().unwrap_or_default();
        let ok = !user.is_empty()
            && host.contains('.')
            && tld.len() >= 2
            && tld.bytes().all(|b| b.is_ascii_alphabetic());
        return ok.then_some("MAIL");
    }
    let key = [
        "sk-",
        "sk_",
        "ghp_",
        "gho_",
        "github_pat_",
        "AKIA",
        "xoxb-",
        "xoxp-",
        "AIza",
        "glpat-",
    ]
    .iter()
    .any(|p| w.starts_with(p));
    (key && w.len() >= 20).then_some("KEY")
}

impl Veil {
    fn cover(&mut self, kind: &'static str, real: &str) -> String {
        if let Some(c) = self.code.get(real) {
            return c.clone();
        }
        let n = self.count.entry(kind).or_insert(0);
        *n += 1;
        let code = format!("[[{kind}_{n}]]");
        self.code.insert(real.to_owned(), code.clone());
        self.real.insert(code.clone(), real.to_owned());
        code
    }

    /// 换成代号。同一个号码每次都是同一个代号，模型仍能看出它们是同一个。
    pub fn hide(&mut self, s: &str) -> String {
        let mut out = String::with_capacity(s.len());
        let mut rest = s;
        while let Some(first) = rest.chars().next() {
            let wordy = |c: char| {
                c.is_ascii_alphanumeric() || matches!(c, '@' | '.' | '_' | '-' | '+' | '%')
            };
            if !wordy(first) {
                out.push(first);
                rest = rest.get(first.len_utf8()..).unwrap_or_default();
                continue;
            }
            // 数字串允许中间夹单个空格或短横，如 6222 0212 3456 7890。
            let mut end = 0;
            let mut gap = false;
            for (i, c) in rest.char_indices() {
                if c.is_ascii_digit() || (matches!(c, 'x' | 'X') && end == 17) {
                    (end, gap) = (i + 1, false);
                } else if matches!(c, ' ' | '-') && !gap && i > 0 {
                    gap = true;
                } else {
                    break;
                }
            }
            let clean = !rest
                .get(end..)
                .and_then(|r| r.chars().next())
                .is_some_and(|c| c.is_ascii_alphanumeric());
            let run = rest.get(..end).unwrap_or_default();
            if clean
                && end >= 11
                && let Some(k) = numeric_kind(run)
            {
                out.push_str(&self.cover(k, run));
                rest = rest.get(end..).unwrap_or_default();
                continue;
            }
            let stop = rest.find(|c| !wordy(c)).unwrap_or(rest.len());
            let word = rest.get(..stop).unwrap_or_default();
            let core = word.trim_end_matches(['.', '-', '_']);
            if let Some(k) = word_kind(core) {
                out.push_str(&self.cover(k, core));
                rest = rest.get(core.len()..).unwrap_or_default();
            } else {
                out.push_str(word);
                rest = rest.get(stop..).unwrap_or_default();
            }
        }
        out
    }

    /// 换回真实内容。遇到没发出去过的代号返回 `Err`，说明模型编造了一个，这一步不能执行。
    pub fn show(&self, s: &str) -> Result<String, String> {
        let mut out = String::with_capacity(s.len());
        let mut rest = s;
        while let Some(at) = rest.find("[[") {
            out.push_str(rest.get(..at).unwrap_or_default());
            let tail = rest.get(at..).unwrap_or_default();
            let end = tail.find("]]").map(|e| e + 2);
            let code = end.and_then(|e| tail.get(..e)).unwrap_or_default();
            if let Some(real) = self.real.get(code) {
                out.push_str(real);
                rest = tail.get(code.len()..).unwrap_or_default();
            } else if KINDS.iter().any(|(k, _)| {
                code.get(2..)
                    .is_some_and(|c| c.starts_with(&format!("{k}_")))
            }) {
                return Err(code.to_owned());
            } else {
                out.push_str("[[");
                rest = tail.get(2..).unwrap_or_default();
            }
        }
        out.push_str(rest);
        Ok(out)
    }

    /// 流式文字换回。代号可能被切成两半，拿不准的尾巴先留着。
    pub fn show_stream(&mut self, delta: &str) -> String {
        self.held.push_str(delta);
        let cut = match self.held.rfind('[') {
            Some(i)
                if self.held.len() - i < 24
                    && !self.held.get(i..).is_some_and(|t| t.contains("]]")) =>
            {
                if i > 0 && self.held.as_bytes().get(i - 1) == Some(&b'[') {
                    i - 1
                } else {
                    i
                }
            }
            _ => self.held.len(),
        };
        let ready: String = self.held.drain(..cut).collect();
        self.show(&ready).unwrap_or(ready)
    }

    pub fn flush(&mut self) -> String {
        let rest = std::mem::take(&mut self.held);
        self.show(&rest).unwrap_or(rest)
    }

    /// 一共藏了哪些，给外发清单用。
    pub fn tally(&self) -> Vec<(&'static str, u32)> {
        KINDS
            .iter()
            .filter_map(|(k, name)| self.count.get(k).map(|n| (*name, *n)))
            .collect()
    }
}
