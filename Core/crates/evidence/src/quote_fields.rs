//! Small, deterministic readers for vendor quote fields. A price is a whole
//! cell, never the first convenient number in conditional prose.
use crate::Money;

/// A single evidence row must correspond to a single source line. A quoted
/// comma or quote is fine. A broken or multiline CSV field is ambiguous.
fn csv(line: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut field = String::new();
    let mut chars = line.chars().peekable();
    let (mut quoted, mut closed) = (false, false);
    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                chars.next();
                field.push('"');
            }
            '"' if quoted => {
                quoted = false;
                closed = true;
            }
            '"' if !closed && field.trim().is_empty() => {
                quoted = true;
            }
            ',' if !quoted => {
                out.push(field.trim().into());
                field.clear();
                closed = false;
            }
            '"' => return Vec::new(),
            ch if closed && !ch.is_whitespace() => return Vec::new(),
            ch => field.push(ch),
        }
    }
    if quoted {
        return Vec::new();
    }
    out.push(field.trim().into());
    out
}

pub(super) fn split_cells(line: &str) -> Vec<String> {
    let t = line.trim_matches([' ', '\u{3000}']);
    if t.contains('\t') {
        return t.split('\t').map(|s| s.trim().to_owned()).collect();
    }
    if t.contains('|') {
        let t = t.strip_prefix('|').unwrap_or(t);
        let t = t.strip_suffix('|').unwrap_or(t);
        return t.split('|').map(|s| s.trim().to_owned()).collect();
    }
    let mut cells = Vec::new();
    let mut cur = String::new();
    let mut gap = 0;
    for c in t.chars() {
        if c == ' ' || c == '\u{3000}' {
            gap += if c == ' ' { 1 } else { 2 };
            continue;
        }
        if gap >= 2 && !cur.is_empty() {
            cells.push(std::mem::take(&mut cur));
        } else if gap == 1 {
            cur.push(' ');
        }
        gap = 0;
        cur.push(c);
    }
    if !cur.is_empty() {
        cells.push(cur);
    }
    if (cells.len() < 2 || t.starts_with('"')) && t.contains(',') {
        return csv(t);
    }
    cells
}

pub(super) fn labelled<'a>(line: &'a str, labels: &[&str]) -> Option<&'a str> {
    let line = line.trim();
    // A workbook often uses two adjacent cells for "Supplier" and
    // "Shipping". Never classify a longer item row as metadata.
    let (key, contents) = if let Some((k, v)) = line.split_once('\t') {
        if v.contains('\t') {
            return None;
        }
        (k.trim_end_matches(['：', ':']), v)
    } else if let Some(pair) = line.split_once(['：', ':']) {
        pair
    } else {
        let (k, v) = line.split_once(',')?;
        if v.contains([',', '"']) {
            return None;
        }
        (k, v)
    };
    labels
        .iter()
        .any(|k| key.trim().eq_ignore_ascii_case(k))
        .then(|| contents.trim())
}

pub(super) fn percent(s: &str) -> Option<Money> {
    let value = Money::parse(s.trim_end().strip_suffix(['%', '％'])?.trim())?;
    (value.0 % 100 == 0 && value.0 <= 1_000_000).then_some(Money(value.0 / 100))
}

pub(super) fn quantity(s: &str) -> Option<(Money, String)> {
    let s = s.trim();
    let end = s
        .find(|c: char| !c.is_ascii_digit() && !".,，".contains(c))
        .unwrap_or(s.len());
    let n = Money::parse(&s[..end])?;
    let u = s[end..].trim();
    if n.0 == 0
        || u.len() > 64
        || !u.chars().all(char::is_alphabetic)
        || ["or", "to", "approx", "以上", "以下", "起"]
            .iter()
            .any(|x| u.eq_ignore_ascii_case(x))
    {
        return None;
    }
    Some((n, u.to_owned()))
}

const CURRENCIES: &[(&str, &str)] = &[
    ("USD", "USD"),
    ("US$", "USD"),
    ("EUR", "EUR"),
    ("€", "EUR"),
    ("GBP", "GBP"),
    ("£", "GBP"),
    ("CNY", "CNY"),
    ("RMB", "CNY"),
    ("人民币", "CNY"),
    ("元", "CNY"),
    ("JPY", "JPY"),
    ("日元", "JPY"),
    ("CAD", "CAD"),
    ("AUD", "AUD"),
    ("HKD", "HKD"),
    ("SGD", "SGD"),
    ("CHF", "CHF"),
    ("₹", "INR"),
    ("INR", "INR"),
    ("NT$", "TWD"),
    ("TWD", "TWD"),
    ("¥", "¥"),
    ("￥", "¥"),
    ("$", "$"),
];

pub(super) fn currency(s: &str) -> Option<&'static str> {
    CURRENCIES
        .iter()
        .find_map(|(symbol, code)| s.trim().eq_ignore_ascii_case(symbol).then_some(*code))
}

pub(super) fn combine(unit: &mut Option<String>, other: Option<&str>) -> bool {
    let Some(other) = other else { return true };
    match unit.as_deref() {
        None => *unit = Some(other.into()),
        Some(a) if a == other => (),
        Some("¥") if matches!(other, "CNY" | "JPY") => *unit = Some(other.into()),
        Some("CNY" | "JPY") if other == "¥" => (),
        Some("$") if matches!(other, "USD" | "CAD" | "AUD" | "SGD" | "HKD") => {
            *unit = Some(other.into())
        }
        Some("USD" | "CAD" | "AUD" | "SGD" | "HKD") if other == "$" => (),
        _ => return false,
    }
    true
}

pub(super) fn amount(s: &str) -> Option<(Money, Option<&'static str>)> {
    let s = s.trim();
    let start = s.find(|c: char| c.is_ascii_digit())?;
    let end = s.rfind(|c: char| c.is_ascii_digit())? + 1;
    let prefix = s[..start].trim();
    let suffix = s[end..].trim();
    let code = match (prefix, suffix) {
        ("", "") => None,
        (a, "") | ("", a) => Some(currency(a)?),
        (a, b) if currency(a)? == currency(b)? => Some(currency(a)?),
        _ => return None,
    };
    Some((Money::parse(&s[start..end])?, code))
}

pub(super) fn shipping(s: &str) -> Option<(Money, Option<&'static str>)> {
    let s = s.trim().trim_end_matches(['。', '.']).trim();
    let main = match s.split_once(['（', '(']) {
        Some((main, note)) => {
            let note = note.strip_suffix(['）', ')'])?.trim();
            if ![
                "整单",
                "本市自提，免运费",
                "含税",
                "flat",
                "per order",
                "whole order",
            ]
            .iter()
            .any(|v| note.eq_ignore_ascii_case(v))
            {
                return None;
            }
            main.trim()
        }
        None => s,
    };
    if [
        "包邮",
        "免运费",
        "免邮",
        "free",
        "included",
        "free shipping",
        "no charge",
    ]
    .iter()
    .any(|x| main.eq_ignore_ascii_case(x))
    {
        return Some((Money::ZERO, None));
    }
    amount(main)
}

pub(super) struct Header {
    pub item: usize,
    pub qty: Option<usize>,
    pub unit: Option<usize>,
    pub price: usize,
    pub tax: Option<usize>,
    pub price_includes_tax: Option<bool>,
    pub currency: Option<&'static str>,
    pub width: usize,
}

pub(super) fn read_header(cells: &[String]) -> Option<Header> {
    let lowered: Vec<_> = cells
        .iter()
        .map(|c| c.trim_matches('*').trim().to_ascii_lowercase())
        .collect();
    let find = |names: &[&str]| {
        lowered.iter().position(|c| {
            names.iter().any(|k| {
                c == k
                    || c.strip_prefix(k)
                        .is_some_and(|x| x.starts_with(['(', '（', '/', ' ', '%']))
            })
        })
    };
    let item = find(&[
        "品名",
        "名称",
        "商品名称",
        "产品名称",
        "产品",
        "物料",
        "物料名称",
        "货品",
        "货品名称",
        "item",
        "item name",
        "product",
        "product name",
        "description",
        "sku",
    ])?;
    let price = lowered.iter().position(|c| {
        c.contains("单价")
            || c.contains("价格")
            || c.starts_with("unit price")
            || c.starts_with("price ")
            || c == "price"
            || c.starts_with("unit cost")
    })?;
    if price == item {
        return None;
    }
    let head = &lowered[price];
    let contains = |tags: &[&str]| tags.iter().any(|k| head.contains(k));
    let price_includes_tax = if contains(&[
        "不含税",
        "未税",
        "税前",
        "before tax",
        "excl. tax",
        "excl tax",
        "excluding tax",
        "ex tax",
        "ex-tax",
        "pre-tax",
        "excl. vat",
        "excl vat",
        "excluding vat",
        "ex vat",
    ]) {
        Some(false)
    } else if contains(&[
        "含税",
        "税后",
        "incl. tax",
        "incl tax",
        "including tax",
        "tax included",
        "tax inclusive",
        "incl. vat",
        "incl vat",
        "including vat",
        "vat included",
    ]) {
        Some(true)
    } else {
        None
    };
    let currency = head
        .split(|c: char| !c.is_alphanumeric() && !"$€¥￥£₹".contains(c))
        .find_map(currency);
    Some(Header {
        item,
        price,
        price_includes_tax,
        currency,
        width: cells.len(),
        qty: find(&["数量", "qty", "qty.", "quantity", "count"]),
        unit: find(&["单位", "unit", "uom"]).filter(|x| *x != price),
        tax: find(&["税率", "tax rate", "tax", "vat", "vat rate", "gst"]),
    })
}
