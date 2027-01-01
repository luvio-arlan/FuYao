//! Wall-clock offsets anchored to an explicit time, never a guessed device
//! time, timezone, date or reminder. Output uses the 24-hour clock.
use super::{integer, prefix, suffix};

fn number(text: &str) -> Option<i32> {
    i32::try_from(integer(text.trim())?).ok()
}

fn clock(input: &str) -> Option<i32> {
    let input = input.trim();
    let (s, meridian) = if let Some(t) = prefix(input, &["下午", "晚上", "中午"]) {
        (t, Some(true))
    } else if let Some(t) = suffix(input, &["pm"]) {
        (t, Some(true))
    } else if let Some(t) = prefix(input, &["上午", "凌晨", "早上"]) {
        (t, Some(false))
    } else if let Some(t) = suffix(input, &["am"]) {
        (t, Some(false))
    } else {
        (input, None)
    };
    let (hour, min) = if let Some((a, b)) = s.split_once([':', '：']) {
        if a.len() > 2 || b.len() != 2 || !a.bytes().chain(b.bytes()).all(|c| c.is_ascii_digit()) {
            return None;
        }
        (number(a)?, number(b)?)
    } else {
        let (a, b) = s.split_once(['点', '时'])?;
        (
            number(a)?,
            match b {
                "整" | "" => 0,
                "半" => 30,
                "一刻" => 15,
                "三刻" => 45,
                _ => number(b.strip_suffix('分').unwrap_or(b))?,
            },
        )
    };
    let h = match meridian {
        Some(pm) if (1..=12).contains(&hour) => hour % 12 + if pm { 12 } else { 0 },
        Some(_) => return None,
        None if hour < 24 => hour,
        None => return None,
    };
    (min < 60).then(|| h * 60 + min)
}

fn duration(s: &str) -> Option<i32> {
    let hours = ["小时", "hours", "hour", "hrs", "hr"];
    let minutes = ["分钟", "分", "minutes", "minute", "mins", "min"];
    let s = s.trim();
    if s == "半小时" {
        return Some(30);
    }
    let n = if let Some(t) = suffix(s, &minutes) {
        if let Some((a, b)) = hours.iter().find_map(|p| t.split_once(p)) {
            let b = b.trim_start();
            let b = prefix(b, &["and ", "零"]).unwrap_or(b);
            number(a)?.checked_mul(60)?.checked_add(number(b)?)?
        } else {
            number(t)?
        }
    } else {
        number(suffix(s, &hours)?)?.checked_mul(60)?
    };
    (n <= 1440).then_some(n)
}

fn offset(s: &str) -> Option<(i32, i32)> {
    if let Some(rest) = s.strip_prefix("if it is ") {
        let (at, question) = rest.split_once(", what time ")?;
        let base = clock(at.strip_suffix(" now").unwrap_or(at))?;
        if let Some(d) = prefix(question, &["will it be in ", "is it in "]) {
            return Some((base, duration(d)?));
        }
        let span = prefix(question, &["was it ", "will it be ", "is it ", "is "])?;
        for (end, sign) in [(" earlier", -1), (" later", 1), (" ago", -1)] {
            if let Some(d) = span.strip_suffix(end) {
                return Some((base, sign * duration(d)?));
            }
        }
        return None;
    }
    if let Some(rest) = s.strip_prefix("if it will be ") {
        let (a, b) = rest
            .strip_suffix(", what time is it now")?
            .split_once(" in ")?;
        return Some((clock(a)?, -duration(b)?));
    }
    if let Some(rest) = s.strip_prefix("if it was ") {
        let (a, b) = rest
            .strip_suffix(" ago, what time is it now")?
            .split_once(' ')?;
        return Some((clock(a)?, duration(b)?));
    }
    for (word, sign) in [
        (" before ", -1),
        (" after ", 1),
        (" earlier than ", -1),
        (" later than ", 1),
    ] {
        if let Some((a, b)) = s.split_once(word) {
            return Some((clock(b)?, sign * duration(a)?));
        }
    }
    let compact: String = s.chars().filter(|c| !c.is_whitespace()).collect();
    if let Some(t) = suffix(
        &compact,
        &[
            "，现在是几点",
            ",现在是几点",
            "现在是几点",
            "，现在几点",
            ",现在几点",
            "现在几点",
            "，现在是什么时间",
        ],
    ) {
        for (mark, sign) in [("以后是", -1), ("后是", -1), ("以前是", 1), ("前是", 1)] {
            if let Some((d, c)) = t.split_once(mark) {
                return Some((clock(c)?, sign * duration(d)?));
            }
        }
    }
    let t = suffix(&compact, &["是几点钟", "是几点", "几点", "是什么时间"]).unwrap_or(&compact);
    for (word, sign) in [
        ("往前推", -1),
        ("往后推", 1),
        ("向前推", -1),
        ("向后推", 1),
        ("加上", 1),
        ("加", 1),
        ("减去", -1),
        ("减", -1),
    ] {
        if let Some((c, d)) = t.split_once(word) {
            return Some((clock(c)?, sign * duration(d)?));
        }
    }
    None
}

pub(super) fn time(s: &str) -> Option<String> {
    let (start, delta) = offset(s)?;
    let result = (start + delta).rem_euclid(1440);
    Some(format!("{:02}:{:02}", result / 60, result % 60))
}
