use super::{integer, prefix};

/// Reduced exact values. Discard overflow or division by zero without
/// changing the expression. The host can then ask for a reformulation.
#[derive(Clone, Copy)]
struct Ratio(i128, i128);

impl Ratio {
    fn new(n: i128, d: i128) -> Option<Self> {
        if d == 0 {
            return None;
        }
        let (mut a, mut b) = (n.checked_abs()?, d.checked_abs()?);
        while b != 0 {
            (a, b) = (b, a % b);
        }
        let divisor = a * d.signum();
        Some(Self(n / divisor, d / divisor))
    }

    fn plus(self, other: Self, sign: i128) -> Option<Self> {
        let n = self
            .0
            .checked_mul(other.1)?
            .checked_add(other.0.checked_mul(self.1)?.checked_mul(sign)?)?;
        Self::new(n, self.1.checked_mul(other.1)?)
    }

    fn times(self, other: Self) -> Option<Self> {
        Self::new(self.0.checked_mul(other.0)?, self.1.checked_mul(other.1)?)
    }

    fn display(self) -> Option<String> {
        let (n, d) = (self.0, self.1);
        if d == 1 {
            return Some(n.to_string());
        }
        let sign = if n < 0 { "-" } else { "" };
        let abs = n.checked_abs()?;
        let mut result = format!("{sign}{}.", abs / d);
        let mut left = abs % d;
        for _ in 0..18 {
            let Some(next) = left.checked_mul(10) else {
                break;
            };
            result.push(char::from_digit(u32::try_from(next / d).ok()?, 10)?);
            left = next % d;
            if left == 0 {
                return Some(result);
            }
        }
        Some(format!("{n}/{d}"))
    }
}

struct Parser<'a> {
    rest: &'a str,
    ops: usize,
}

impl Parser<'_> {
    fn take(&mut self, signs: &[&str]) -> bool {
        if let Some(rest) = prefix(self.rest.trim_start(), signs) {
            self.rest = rest;
            return true;
        }
        false
    }

    fn number(&mut self) -> Option<Ratio> {
        let s = self.rest.trim_start();
        let end = s
            .find(|c: char| !c.is_ascii_digit() && !"零〇一二两三四五六七八九十百千万.".contains(c))
            .unwrap_or(s.len());
        let (n, tail) = s.split_at(end);
        self.rest = tail;
        if let Some((a, b)) = n.split_once('.') {
            if a.is_empty()
                || b.is_empty()
                || !b.bytes().all(|x| x.is_ascii_digit())
                || !a.bytes().all(|x| x.is_ascii_digit())
            {
                return None;
            }
            let value = integer(&format!("{a}{b}"))?;
            Ratio::new(value, 10_i128.checked_pow(u32::try_from(b.len()).ok()?)?)
        } else {
            Some(Ratio(integer(n)?, 1))
        }
    }

    fn factor(&mut self, depth: u8) -> Option<Ratio> {
        if depth > 12 {
            return None;
        }
        let negative = self.take(&["-", "−", "负"]);
        let mut value = if self.take(&["(", "（"]) {
            let r = self.sum(depth + 1)?;
            if !self.take(&[")", "）"]) {
                return None;
            }
            r
        } else {
            self.number()?
        };
        if negative {
            value.0 = value.0.checked_neg()?;
        }
        if self.take(&["%", "％"]) {
            value = value.times(Ratio(1, 100))?;
            if self.take(&["of ", "的"]) {
                self.ops += 1;
                value = value.times(self.factor(depth + 1)?)?;
            }
        }
        Some(value)
    }

    fn product(&mut self, depth: u8) -> Option<Ratio> {
        let mut value = self.factor(depth)?;
        loop {
            let divide = if self.take(&["/", "÷", "除以", "divided by "]) {
                true
            } else if self.take(&["×", "*", "乘以", "乘", "times ", "multiplied by "]) {
                false
            } else {
                return Some(value);
            };
            let other = self.factor(depth)?;
            value = value.times(if divide {
                Ratio(other.1, other.0)
            } else {
                other
            })?;
            self.ops += 1;
        }
    }

    fn sum(&mut self, depth: u8) -> Option<Ratio> {
        let mut value = self.product(depth)?;
        loop {
            let sign = if self.take(&["+", "＋", "加上", "加", "plus "]) {
                1
            } else if self.take(&["-", "−", "减去", "减", "minus "]) {
                -1
            } else {
                return Some(value);
            };
            value = value.plus(self.product(depth)?, sign)?;
            self.ops += 1;
        }
    }
}

pub(super) fn solve(s: &str) -> Option<String> {
    let mut parser = Parser { rest: s, ops: 0 };
    let result = parser.sum(0)?;
    if parser.ops == 0 || !parser.rest.trim().is_empty() {
        return None;
    }
    result.display()
}
