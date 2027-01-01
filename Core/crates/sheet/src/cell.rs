use std::fmt::{self, Display, Formatter};
use std::str::FromStr;

use crate::{Error, Result};
use serde_json::Value;

pub const ROWS: u32 = 1_048_576;
pub const COLS: u32 = 16_384;

/// Row-major order is also the order of cells in a SpreadsheetML document.
#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub struct Addr {
    pub row: u32,
    pub col: u32,
}
impl Addr {
    pub fn new(row: u32, col: u32) -> Result<Self> {
        if !(1..=ROWS).contains(&row) || !(1..=COLS).contains(&col) {
            return Err(Error::Address);
        }
        Ok(Self { row, col })
    }
}

impl FromStr for Addr {
    type Err = Error;
    fn from_str(s: &str) -> Result<Self> {
        if s.len() > 10 || !s.is_ascii() {
            return Err(Error::Address);
        }
        let i = s.bytes().take_while(u8::is_ascii_alphabetic).count();
        if !(1..=3).contains(&i) {
            return Err(Error::Address);
        }
        let (name, row) = s.split_at(i);
        if row.starts_with('0') || !row.bytes().all(|b| b.is_ascii_digit()) {
            return Err(Error::Address);
        }
        let col = name.bytes().fold(0u32, |n, b| {
            n * 26 + u32::from(b.to_ascii_uppercase() - b'A' + 1)
        });
        Self::new(row.parse().map_err(|_| Error::Address)?, col)
    }
}

impl Display for Addr {
    fn fmt(&self, f: &mut Formatter<'_>) -> fmt::Result {
        let mut n = self.col;
        let mut s = String::with_capacity(3);
        while n > 0 {
            n -= 1;
            s.insert(0, char::from(b'A' + (n % 26) as u8));
            n /= 26;
        }
        write!(f, "{s}{}", self.row)
    }
}

#[derive(Clone, Copy)]
pub struct Area(pub Addr, pub Addr);
impl Area {
    pub fn parse(s: &str) -> Result<Self> {
        let (a, b) = s.split_once(':').unwrap_or((s, s));
        let start: Addr = a.replace('$', "").parse()?;
        let end: Addr = b.replace('$', "").parse()?;
        if start.row > end.row || start.col > end.col {
            return Err(Error::Address);
        }
        Ok(Self(start, end))
    }
    pub fn include(&mut self, a: Addr) {
        self.0.row = self.0.row.min(a.row);
        self.0.col = self.0.col.min(a.col);
        self.1.row = self.1.row.max(a.row);
        self.1.col = self.1.col.max(a.col);
    }
    #[cfg(test)]
    pub fn contains(self, a: Addr) -> bool {
        (self.0.row..=self.1.row).contains(&a.row) && (self.0.col..=self.1.col).contains(&a.col)
    }
}

/// Text is always emitted as inlineStr. A string beginning with = or + cannot
/// become an Excel formula. Do not infer a number from an identifier such as 001.
#[derive(Clone, Debug, PartialEq)]
pub enum Scalar {
    Text(String),
    Numeric(String),
    Boolean(bool),
    Formula,
    Unsupported,
}

impl Scalar {
    pub fn from_value(value: &Value) -> Result<Self> {
        let cell = match value {
            Value::String(s) => Self::Text(s.clone()),
            Value::Bool(b) => Self::Boolean(*b),
            Value::Number(n) => Self::Numeric(n.to_string()),
            _ => return Err(Error::Value),
        };
        cell.validate()?;
        Ok(cell)
    }

    pub fn validate(&self) -> Result<()> {
        match self {
            Self::Text(s) => {
                if s.trim().is_empty()
                    || s.encode_utf16().count() > 32_767
                    || s.chars().any(|c| {
                        (c < ' ' && !matches!(c, '\t' | '\n'))
                            || matches!(c, '\u{fffe}' | '\u{ffff}')
                    })
                {
                    return Err(Error::Value);
                }
                // Excel may interpret _xHHHH_ sequences as control characters.
                // Avoid silently changing the user's text in a spreadsheet reader.
                if s.as_bytes().windows(7).any(|w| {
                    w[0] == b'_'
                        && w[1].eq_ignore_ascii_case(&b'x')
                        && w[6] == b'_'
                        && w[2..6].iter().all(u8::is_ascii_hexdigit)
                }) {
                    return Err(Error::Value);
                }
            }
            Self::Numeric(s) => {
                if !s.parse::<f64>().is_ok_and(f64::is_finite)
                    || s.split(['e', 'E'])
                        .next()
                        .unwrap_or("")
                        .bytes()
                        .filter(u8::is_ascii_digit)
                        .skip_while(|b| *b == b'0')
                        .count()
                        > 15
                {
                    return Err(Error::Value);
                }
            }
            Self::Boolean(_) => {}
            Self::Formula | Self::Unsupported => return Err(Error::Value),
        }
        Ok(())
    }

    pub fn as_str(&self) -> &str {
        match self {
            Self::Text(s) | Self::Numeric(s) => s,
            Self::Boolean(true) => "TRUE",
            Self::Boolean(false) => "FALSE",
            Self::Formula => "[formula]",
            Self::Unsupported => "[not editable]",
        }
    }

    pub fn xml(&self, addr: Addr, prefix: &str, style: Option<u32>) -> String {
        let style = style.map(|s| format!(r#" s="{s}""#)).unwrap_or_default();
        let (kind, content) = match self {
            Self::Text(s) => (
                "inlineStr",
                format!(
                    "<{prefix}is><{prefix}t xml:space=\"preserve\">{}</{prefix}t></{prefix}is>",
                    quick_xml::escape::escape(s.as_str())
                ),
            ),
            Self::Numeric(n) => ("n", format!("<{prefix}v>{n}</{prefix}v>")),
            Self::Boolean(b) => ("b", format!("<{prefix}v>{}</{prefix}v>", u8::from(*b))),
            _ => return String::new(),
        };
        format!(r#"<{prefix}c r="{addr}"{style} t="{kind}">{content}</{prefix}c>"#)
    }
}
