//! 定点金额：万分之一元。不用浮点，溢出即视为未知。

use serde::{Deserialize, Serialize};

const SCALE: i128 = 10_000;
const CENT: i128 = 100;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct Money(pub i64);

fn div_round(n: i128, d: i128) -> i128 {
    let half = d / 2;
    if n >= 0 {
        (n + half) / d
    } else {
        (n - half) / d
    }
}

impl Money {
    pub const ZERO: Self = Self(0);

    fn from_i128(v: i128) -> Option<Self> {
        i64::try_from(v).ok().map(Self)
    }

    /// 解析「1,280.50」这类数字；多于四位小数或含杂字返回 `None`。
    pub fn parse(s: &str) -> Option<Self> {
        let raw = s.trim();
        // Only an integer component may contain thousands separators.
        // "12,50" can be a decimal in another locale. Never turn it into 1250.
        let (whole, frac) = raw.split_once('.').unwrap_or((raw, ""));
        if raw.ends_with('.') || whole.is_empty() || frac.len() > 4 || whole.len() > 32 {
            return None;
        }
        if whole.contains([',', '，']) {
            let mut groups = whole.split([',', '，']);
            if !groups.next().is_some_and(|g| (1..=3).contains(&g.len()))
                || groups.any(|g| g.len() != 3)
                || (whole.contains(',') && whole.contains('，'))
            {
                return None;
            }
        }
        let int = whole.replace([',', '，'], "");
        if !int.bytes().all(|b| b.is_ascii_digit()) || !frac.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        let whole: i128 = int.parse().ok()?;
        let part: i128 = format!("{frac:0<4}").parse().ok()?;
        Self::from_i128(whole.checked_mul(SCALE)?.checked_add(part)?)
    }

    pub fn plus(self, o: Self) -> Option<Self> {
        self.0.checked_add(o.0).map(Self)
    }

    /// 与同为定点数的数量或比率相乘，四舍五入到分。
    pub fn times(self, o: Self) -> Option<Self> {
        let raw = i128::from(self.0).checked_mul(i128::from(o.0))?;
        Self::from_i128(div_round(raw, SCALE * CENT) * CENT)
    }

    /// 含税价折算为不含税价：price / (1 + rate)。
    pub fn untaxed(self, rate: Self) -> Option<Self> {
        if rate.0 < 0 {
            return None;
        }
        let d = SCALE + i128::from(rate.0);
        Self::from_i128(div_round(i128::from(self.0).checked_mul(SCALE)?, d))
    }

    /// Extend a tax-inclusive price before rounding. Multiplying an already
    /// rounded display price by a large quantity can change the line by cents.
    pub(crate) fn net_line(self, qty: Self, rate: Self) -> Option<Self> {
        if rate.0 < 0 {
            return None;
        }
        let numerator = i128::from(self.0).checked_mul(i128::from(qty.0))?;
        let denominator = (SCALE + i128::from(rate.0)) * CENT;
        Self::from_i128(div_round(numerator, denominator) * CENT)
    }

    /// Cache an XLSX division at spreadsheet precision, without changing
    /// the four-decimal display price used for the review table.
    pub(crate) fn net_unit_decimal(self, rate: Self) -> Option<String> {
        if self.0 < 0 || rate.0 < 0 {
            return None;
        }
        const DEC: i128 = 1_000_000_000_000_000;
        let value = div_round(i128::from(self.0) * DEC, SCALE + i128::from(rate.0));
        Some(format!("{}.{:015}", value / DEC, value % DEC))
    }

    /// 两位小数，千分位；超过两位的尾数如实保留。
    pub fn display(self) -> String {
        let neg = self.0 < 0;
        let v = self.0.unsigned_abs();
        let (whole, frac) = (v / 10_000, v % 10_000);
        let digits = whole.to_string();
        let mut out = String::new();
        for (i, c) in digits.chars().enumerate() {
            if i > 0 && (digits.len() - i) % 3 == 0 {
                out.push(',');
            }
            out.push(c);
        }
        let f = format!("{frac:04}");
        let tail = if f.ends_with("00") {
            f.get(..2).unwrap_or("00")
        } else {
            f.trim_end_matches('0')
        };
        format!("{}{out}.{tail}", if neg { "-" } else { "" })
    }

    /// 供表格公式使用的裸数字。
    pub fn plain(self) -> String {
        self.display().replace(',', "")
    }

    /// 数量显示：去掉多余小数。
    pub fn quantity(self) -> String {
        let s = self.plain();
        s.strip_suffix(".00").map_or(s.clone(), str::to_owned)
    }

    /// 比率显示为百分比。
    pub fn percent(self) -> String {
        let p = Self(self.0.saturating_mul(100));
        format!("{}%", p.quantity())
    }
}

#[cfg(test)]
mod tests {
    use super::Money;

    fn m(s: &str) -> Money {
        Money::parse(s).unwrap_or(Money(-1))
    }

    #[test]
    fn parses_and_prints() {
        assert_eq!(m("5,236.4").display(), "5,236.40");
        assert_eq!(m("119.505").display(), "119.505");
        assert_eq!(m("40").quantity(), "40");
        assert_eq!(m("0.13").percent(), "13%");
        assert_eq!(Money::parse("12元"), None);
        assert_eq!(Money::parse(""), None);
    }

    #[test]
    fn rounds_half_up_to_cents() {
        assert_eq!(m("0.05").times(m("0.1")), Some(m("0.01")));
        assert_eq!(m("5510").times(m("0.13")), Some(m("716.30")));
        assert_eq!(m("113").untaxed(m("0.13")), Some(m("100")));
    }

    #[test]
    fn never_round_a_unit_before_multiplying_it() {
        let gross = m("10");
        let rate = m("0.13");
        assert_eq!(gross.net_line(m("210"), rate), Some(m("1858.41")));
        assert_eq!(
            gross.net_unit_decimal(rate).as_deref(),
            Some("8.849557522123894")
        );
        assert_eq!(gross.untaxed(Money(-10_000)), None);
    }

    #[test]
    fn overflow_is_unknown_not_wrapped() {
        assert_eq!(Money(i64::MAX).plus(Money(1)), None);
        assert_eq!(Money(i64::MAX).times(Money(i64::MAX)), None);
    }
}
