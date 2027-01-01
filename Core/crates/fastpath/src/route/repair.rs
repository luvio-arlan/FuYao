//! Repairs with no authority to click, type, open or approve. A final
//! cancellation can discard a proposed launch. An overlay can be exchanged
//! only for the other read-only overlay, never for a new arbitrary command.
use crate::{Command, Guide};

pub(super) fn correction(lower: &str) -> Option<Command> {
    if lower.len() > 2048
        || !lower.starts_with("打开")
            && !lower.starts_with("显示")
            && !lower.starts_with("open ")
            && !lower.starts_with("show ")
    {
        return None;
    }
    let s = lower.trim_end_matches(['。', '.', '！', '!', ' ']);
    if s.starts_with("打开")
        && [
            "别开",
            "别打开",
            "都别开",
            "不要打开",
            "不要开",
            "不用打开了",
            "不用开了",
            "算了",
            "算了不打开了",
            "取消",
            "取消打开",
        ]
        .iter()
        .any(|suffix| s.ends_with(suffix))
    {
        return Some(Command::Stop);
    }
    if s.starts_with("open ")
        && [
            "never mind",
            "nevermind",
            "don't open it",
            "do not open it",
            "don’t open it",
            "don't open them",
            "do not open them",
            "don’t open them",
            "cancel that",
            "cancel both",
            "cancel it",
        ]
        .iter()
        .any(|suffix| {
            s.strip_suffix(suffix)
                .is_some_and(|head| head.ends_with([' ', ',', '.']))
        })
    {
        return Some(Command::Stop);
    }
    let mode = if s.starts_with("显示") {
        let line: String = s
            .chars()
            .filter(|c| !c.is_whitespace() && !['，', ',', '。'].contains(c))
            .collect();
        let rest = line
            .strip_prefix("显示编号")
            .or_else(|| line.strip_prefix("显示输入框"))?;
        let rest = ["不对", "算了", "改成", "还是"]
            .iter()
            .find_map(|p| rest.strip_prefix(p))?;
        match rest.strip_prefix("改成").unwrap_or(rest) {
            "显示编号" => Guide::Numbers,
            "显示输入框" => Guide::Fields,
            _ => return None,
        }
    } else if s.starts_with("show ") {
        let line = s
            .split(|c: char| c.is_whitespace() || c == ',' || c == '.')
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" ");
        let rest = line
            .strip_prefix("show numbers ")
            .or_else(|| line.strip_prefix("show fields "))?;
        let rest = rest
            .strip_prefix("no ")
            .or_else(|| rest.strip_prefix("actually "))?;
        match rest.strip_suffix(" instead").unwrap_or(rest) {
            "show numbers" => Guide::Numbers,
            "show fields" => Guide::Fields,
            _ => return None,
        }
    } else {
        return None;
    };
    Some(Command::Guide { mode })
}
