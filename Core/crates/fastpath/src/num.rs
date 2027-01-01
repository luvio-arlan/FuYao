//! 口语数字：「二十」「两百三」「20 块 5」→ 普通小数字符串。

fn digit(c: char) -> Option<u64> {
    Some(match c {
        '零' | '〇' => 0,
        '一' => 1,
        '二' | '两' => 2,
        '三' => 3,
        '四' => 4,
        '五' => 5,
        '六' => 6,
        '七' => 7,
        '八' => 8,
        '九' => 9,
        _ => return None,
    })
}

/// 解析整段中文整数（到万）；有任何不认识的字即失败。
pub(crate) fn chinese(s: &str) -> Option<u64> {
    let (mut total, mut section, mut cur, mut last_unit) = (0u64, 0u64, None::<u64>, 0u64);
    for c in s.chars() {
        if let Some(d) = digit(c) {
            if cur.is_some_and(|x| x != 0) {
                return None;
            }
            cur = Some(d);
            if d == 0 {
                last_unit = 0;
            }
            continue;
        }
        let unit = match c {
            '十' => 10,
            '百' => 100,
            '千' => 1000,
            '万' => {
                if total != 0 {
                    return None;
                }
                total = (section + cur.unwrap_or(0)) * 10_000;
                (section, cur, last_unit) = (0, None, 10_000);
                continue;
            }
            _ => return None,
        };
        // Repeated or ascending units are not a single spoken integer.
        if last_unit > 0 && unit >= last_unit {
            return None;
        }
        section += cur.unwrap_or(1) * unit;
        cur = None;
        last_unit = unit;
    }
    // 「两百三」= 230；「两百零三」= 203。
    let tail = cur.unwrap_or(0) * if last_unit >= 100 { last_unit / 10 } else { 1 };
    Some(total + section + tail)
}

/// 取短语里唯一的金额；出现两个数字则放弃。
pub(crate) fn amount(s: &str) -> Option<String> {
    let s = s
        .trim()
        .trim_start_matches(['是', '为', '算', '按', '就', '：', ':', '='])
        .trim();
    let s = s.strip_suffix("整").unwrap_or(s);
    let s = ["元钱", "块钱", "元", "块"]
        .iter()
        .find_map(|u| s.strip_suffix(u))
        .unwrap_or(s)
        .trim();
    if s.is_empty() {
        return None;
    }
    if fuyaevidence::Money::parse(s).is_some() {
        return Some(s.replace([',', '，'], ""));
    }
    if s.chars()
        .all(|c| digit(c).is_some() || "十百千万".contains(c))
    {
        return chinese(s).map(|n| n.to_string());
    }
    None
}

#[cfg(test)]
mod tests {
    use super::amount;

    #[test]
    fn spoken_amounts() {
        for (s, v) in [
            ("20元", "20"),
            ("是20", "20"),
            ("二十块", "20"),
            ("十五", "15"),
            ("两百三", "230"),
            ("两百零三", "203"),
            ("一千二", "1200"),
            ("一万五", "15000"),
            ("1,200.5元", "1200.5"),
            ("一百一十二元", "112"),
        ] {
            assert_eq!(amount(s).as_deref(), Some(v), "{s}");
        }
        for s in ["", "20到30", "差不多20", "一二三", "再说"] {
            assert_eq!(amount(s), None, "{s}");
        }
    }
}
