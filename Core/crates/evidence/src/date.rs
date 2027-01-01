//! Dates in meeting notes are facts, not relative to the host clock. Keep
//! explicit years. Leave an ambiguous date unassigned with its excerpt.
use crate::Language;
use serde::{Deserialize, Serialize};

const MONTHS: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct CalendarDay {
    pub year: Option<u16>,
    pub month: u8,
    pub day: u8,
}

fn year(raw: &str) -> Option<u16> {
    (raw.len() == 4 && raw.bytes().all(|b| b.is_ascii_digit()))
        .then(|| raw.parse().ok())
        .flatten()
        .filter(|y| *y != 0)
}

fn month(raw: &str) -> Option<u8> {
    let raw = raw.trim_end_matches('.');
    MONTHS
        .iter()
        .position(|m| {
            m.eq_ignore_ascii_case(raw)
                || m[..3].eq_ignore_ascii_case(raw)
                || *m == "September" && raw.eq_ignore_ascii_case("Sept")
        })
        .map(|i| (i + 1) as u8)
}

fn number(raw: &str) -> Option<u8> {
    if raw.len() > 2 || !raw.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    raw.parse().ok()
}

fn clock(t: &str) -> bool {
    let t = t.trim();
    let t = ["am", "pm", "AM", "PM"]
        .iter()
        .find_map(|s| t.strip_suffix(s))
        .unwrap_or(t)
        .trim();
    let Some((h, m)) = t.split_once(':') else {
        return false;
    };
    number(h).is_some_and(|h| h < 24) && m.len() == 2 && number(m).is_some_and(|m| m <= 59)
}

impl CalendarDay {
    fn new(year: Option<u16>, month: u8, day: u8) -> Option<Self> {
        let leap = year.is_none_or(|y| y % 4 == 0 && (y % 100 != 0 || y % 400 == 0));
        let days = match month {
            2 if leap => 29,
            2 => 28,
            4 | 6 | 9 | 11 => 30,
            1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
            _ => return None,
        };
        (day > 0 && day <= days).then_some(Self { year, month, day })
    }

    pub(crate) fn parse(raw: &str, chinese: bool) -> Option<Self> {
        let t = raw
            .trim()
            .trim_end_matches(['。', '.', '，', ','])
            .trim_end();
        if t.len() > 96 {
            return None;
        }
        let t = t
            .split_once(" at ")
            .or_else(|| t.rsplit_once(' '))
            .filter(|(_, time)| clock(time))
            .map_or(t, |(date, _)| date);
        if t.contains('月') {
            let s: String = t.chars().filter(|c| !c.is_whitespace()).collect();
            let (y, rest) = match s.split_once('年') {
                Some((y, r)) => (Some(year(y)?), r),
                None => (None, s.as_str()),
            };
            let (m, d) = rest.split_once('月')?;
            return Self::new(y, number(m)?, number(d.trim_end_matches(['日', '号']))?);
        }
        if t.contains(['/', '-']) {
            let delimiter = if t.contains('-') { '-' } else { '/' };
            let mut parts = t.split(delimiter);
            let (a, b, c) = (parts.next()?, parts.next()?, parts.next());
            if parts.next().is_some() {
                return None;
            }
            if let Some(y) = year(a) {
                return Self::new(Some(y), number(b)?, number(c?)?);
            }
            let y = match c {
                Some(c) => Some(year(c)?),
                None => None,
            };
            let (m, d) = (number(a)?, number(b)?);
            if !chinese && m != d {
                if m > 12 {
                    return Self::new(y, d, m);
                }
                if d <= 12 {
                    return None;
                }
            }
            return Self::new(y, m, d);
        }
        let mut parts = t
            .split(|c: char| c.is_whitespace() || c == ',')
            .filter(|p| !p.is_empty());
        let (a, b) = (parts.next()?, parts.next()?);
        let y = match parts.next() {
            Some(c) => Some(year(c)?),
            None => None,
        };
        if parts.next().is_some() {
            return None;
        }
        if let Some(m) = month(a) {
            Self::new(y, m, number(b)?)
        } else {
            Self::new(y, month(b)?, number(a)?)
        }
    }

    /// Keep dated, yearless and missing buckets separate. Inferring the year
    /// from today's date would make an export change when reopened later.
    pub(crate) fn key(self) -> (u16, u8, u8) {
        (self.year.unwrap_or(u16::MAX - 1), self.month, self.day)
    }

    pub(crate) fn display(self, lang: Language) -> String {
        let Self { year, month, day } = self;
        if lang == Language::Zh {
            let y = year.map_or_else(String::new, |y| format!("{y} 年 "));
            format!("{y}{month} 月 {day} 日")
        } else {
            let y = year.map_or_else(String::new, |y| format!(", {y}"));
            let m = MONTHS
                .get(usize::from(month.saturating_sub(1)))
                .map_or("?", |m| &m[..3]);
            format!("{m} {day}{y}")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn do_not_invent_or_discard_years() {
        for bad in [
            "Feb 29, 2100",
            "2026-04-31",
            "2026-2-29",
            "2026/01-04",
            "02/03",
            "1/5/27",
            "by Friday",
            "3/3 or 4/4",
            "2026-01-01 at 26:19",
            "August 0",
        ] {
            assert!(CalendarDay::parse(bad, false).is_none(), "{bad}");
        }
        for raw in [
            "2028-02-29",
            "2028年2月29日",
            "2028/2/29",
            "February 29, 2028",
            "29 Feb 2028",
            "02/29/2028",
            "29/02/2028",
            "2028-02-29 at 15:20",
        ] {
            assert_eq!(
                CalendarDay::parse(raw, false)
                    .map(|d| d.display(Language::En))
                    .as_deref(),
                Some("Feb 29, 2028"),
                "{raw}"
            );
        }
        for raw in ["3 月 4 日 10:00", "3/4", "3-4", "March 4"] {
            assert_eq!(
                CalendarDay::parse(raw, true)
                    .map(|d| d.display(Language::Zh))
                    .as_deref(),
                Some("3 月 4 日")
            );
        }
    }
}
