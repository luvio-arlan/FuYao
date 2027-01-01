//! A complete expression with known units can be answered offline. Consume
//! the entire utterance or decline. No partial execution, eval or floating
//! point. An answer has no action capability and never requests a screen.
mod arithmetic;
mod clock;

use crate::num;

fn prefix<'a>(s: &'a str, alternatives: &[&str]) -> Option<&'a str> {
    alternatives
        .iter()
        .find_map(|p| s.strip_prefix(p))
        .map(str::trim_start)
}

fn suffix<'a>(s: &'a str, alternatives: &[&str]) -> Option<&'a str> {
    alternatives
        .iter()
        .find_map(|p| s.strip_suffix(p))
        .map(str::trim_end)
}

fn integer(s: &str) -> Option<i128> {
    if s.is_empty() || s.len() > 40 {
        return None;
    }
    if s.bytes().all(|c| c.is_ascii_digit()) {
        return (s.len() <= 18).then(|| s.parse().ok()).flatten();
    }
    // Only accept Chinese place values in descending order in each group.
    let mut previous = 10_000;
    let mut high = false;
    for c in s.chars() {
        let unit = match c {
            '万' if !high && previous != 0 => {
                high = true;
                previous = 10_000;
                continue;
            }
            '千' => 1000,
            '百' => 100,
            '十' => 10,
            '零' | '〇' | '一' | '二' | '两' | '三' | '四' | '五' | '六' | '七' | '八' | '九' =>
            {
                continue;
            }
            _ => return None,
        };
        if unit >= previous {
            return None;
        }
        previous = unit;
    }
    if s.starts_with(['万', '千', '百']) {
        return None;
    }
    num::chinese(s).map(i128::from)
}

pub(super) fn answer(text: &str) -> Option<String> {
    if text.is_empty()
        || text.len() > 512
        || !text
            .chars()
            .any(|c| c.is_ascii_digit() || "一二两三四五六七八九十".contains(c))
    {
        return None;
    }
    let s = text
        .trim_end_matches(['。', '！', '!', ' '])
        .trim_end_matches('.');
    let s = suffix(
        s,
        &[
            "请使用 24 小时制",
            "请使用24小时制",
            "用24小时制",
            "只回复数字",
            "只回答数字",
            "只要数字",
            "只说数字",
            "只给数字",
            "use hh:mm only",
            "use hh:mm",
            "answer in hh:mm",
            "give only the number",
            "reply with only the number",
            "just the number",
            "answer with only the number",
            "use a 24-hour clock",
        ],
    )
    .unwrap_or(s);
    let s = s.trim_end_matches(['?', '？', ',', '，', '。', ' ']);
    let start = prefix(
        s,
        &[
            "算一下",
            "算算",
            "算一算",
            "计算一下",
            "计算",
            "求",
            "what is the value of ",
            "what's the value of ",
            "calculate ",
            "compute ",
            "what is ",
            "what's ",
            "how much is ",
            "what time is ",
            "what time was it ",
        ],
    );
    let body = start
        .unwrap_or(s)
        .trim_start_matches(['，', ',', ':', '：', ' ']);
    if body.contains([':', '：', '点', '时']) {
        return clock::time(body);
    }
    let expr = suffix(
        body,
        &["等于多少", "得多少", "是多少", "等于几", "是多少呢", "="],
    );
    let calculation = expr.unwrap_or(body);
    // Do not treat a bare date, fraction or telephone number as a request.
    if start.is_none()
        && expr.is_none()
        && !calculation.contains(['+', '*', '×', '÷', '乘', '加', '减', '除', '%', '＋', '−'])
        && ![" / ", " - ", " times "]
            .iter()
            .any(|op| calculation.contains(op))
    {
        return None;
    }
    arithmetic::solve(calculation)
}
