//! Visible, row-aligned text for offline reports. It must never be mistaken
//! for the general-purpose, potentially truncated model preview.
use crate::{Error, Result, cell::Scalar, grid::Grid, xml};
use quick_xml::events::Event;
use std::collections::HashMap;
use std::fmt::Write;

const MAX_TEXT: usize = 16 * 1024 * 1024;

#[derive(Clone, Copy, PartialEq, Debug)]
enum Format {
    Number,
    Percent,
    Other,
}

fn custom(code: &str) -> Format {
    let trimmed = code.trim();
    let numeric = trimmed.strip_suffix('%').unwrap_or(trimmed).trim_end();
    if numeric.is_empty()
        || !numeric.contains('0')
        || !numeric.chars().all(|c| matches!(c, '0' | '#' | ',' | '.'))
        || numeric.ends_with(',')
    {
        return Format::Other;
    }
    if numeric != trimmed {
        Format::Percent
    } else {
        Format::Number
    }
}

fn formats(styles: Option<&str>) -> Result<Vec<Format>> {
    let Some(s) = styles else {
        return Ok(Vec::new());
    };
    let mut custom_ids = HashMap::new();
    let mut ids = Vec::new();
    let mut in_table = false;
    xml::walk(s, |e, _, _| {
        match e {
            Event::Start(t) if t.local_name().into_inner() == "numFmt" => {
                let id = xml::required(&t, "numFmtId")?
                    .parse::<u32>()
                    .map_err(|_| Error::Xml)?;
                let kind = custom(&xml::required(&t, "formatCode")?);
                if custom_ids.len() >= 65_536 || custom_ids.insert(id, kind).is_some() {
                    return Err(Error::Unsupported);
                }
            }
            Event::Start(t) if t.local_name().into_inner() == "cellXfs" => in_table = true,
            Event::End(t) if t.local_name().into_inner() == "cellXfs" => in_table = false,
            Event::Start(t) if in_table && t.local_name().into_inner() == "xf" => {
                if ids.len() >= 65_536 {
                    return Err(Error::Limit);
                }
                ids.push(
                    xml::attr(&t, "numFmtId")?
                        .as_deref()
                        .unwrap_or("0")
                        .parse::<u32>()
                        .map_err(|_| Error::Xml)?,
                );
            }
            _ => (),
        }
        Ok(())
    })?;
    // ISO/IEC 29500-1 §18.8.30. In particular, never mistake a date's
    // serial number or an arbitrary custom display mask for a unit price.
    Ok(ids
        .into_iter()
        .map(|id| {
            custom_ids.get(&id).copied().unwrap_or(match id {
                0..=4 | 11 | 37..=40 | 48 => Format::Number,
                9 | 10 => Format::Percent,
                _ => Format::Other,
            })
        })
        .collect())
}

/// Move the decimal separator exactly. Never round a fractional rate to a
/// nearby supported rate, or pass a binary floating point approximation.
fn percent(s: &str) -> Option<String> {
    let s = s.strip_prefix('+').unwrap_or(s);
    let (whole, frac) = s.split_once('.').unwrap_or((s, ""));
    if s.len() > 32
        || (whole.is_empty() && frac.is_empty())
        || !whole
            .bytes()
            .chain(frac.bytes())
            .all(|b| b.is_ascii_digit())
    {
        return None;
    }
    let mut digits = String::with_capacity(s.len() + 2);
    digits.push_str(whole);
    digits.push_str(frac);
    while digits.len() < whole.len() + 2 {
        digits.push('0');
    }
    let (scaled, tail) = digits.split_at(whole.len() + 2);
    let leading = scaled.trim_start_matches('0');
    let mut out = if leading.is_empty() { "0" } else { leading }.to_string();
    let tail = tail.trim_end_matches('0');
    if !tail.is_empty() {
        out.push('.');
        out.push_str(tail);
    }
    out.push('%');
    Some(out)
}

pub(super) fn read(grid: &Grid, styles: Option<&str>) -> Result<String> {
    let formats = formats(styles)?;
    let mut text = String::new();
    let mut row = 1;
    let mut col = 1;
    for (&a, cell) in &grid.cells {
        if !grid.visible(a) {
            continue;
        }
        let Some(value) = &cell.value else { continue };
        if a.row > 100_000 {
            return Err(Error::Limit);
        }
        if a.row != row {
            text.extend(std::iter::repeat_n('\n', (a.row - row) as usize));
            col = 1;
            row = a.row;
        }
        text.extend(std::iter::repeat_n('\t', (a.col - col) as usize));
        col = a.col;
        match value {
            Scalar::Numeric(_) if !grid.standalone(a) => text.push_str("[merged]"),
            Scalar::Numeric(v) => {
                let format = match cell.style {
                    Some(index) => formats
                        .get(index as usize)
                        .copied()
                        .unwrap_or(if index == 0 {
                            Format::Number
                        } else {
                            Format::Other
                        }),
                    None => formats.first().copied().unwrap_or(Format::Number),
                };
                match format {
                    Format::Percent => {
                        text.push_str(percent(v).as_deref().unwrap_or("[percentage]"))
                    }
                    Format::Number => text.push_str(v),
                    Format::Other => text.push_str("[formatted value]"),
                }
            }
            // A single user cell must never introduce another line or a
            // delimiter. For formulas, as_str deliberately omits cached values.
            s => {
                for c in s.as_str().chars() {
                    text.write_char(
                        if matches!(c, '\t' | '\r' | '\n' | '\u{2028}' | '\u{2029}') {
                            ' '
                        } else {
                            c
                        },
                    )
                    .map_err(|_| Error::Value)?;
                }
            }
        }
        if text.len() > MAX_TEXT {
            return Err(Error::Limit);
        }
    }
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn decimal_shift_and_style_references_are_exact() {
        assert_eq!(percent("0.0500").as_deref(), Some("5%"));
        assert_eq!(percent("0.0825").as_deref(), Some("8.25%"));
        assert_eq!(percent("1").as_deref(), Some("100%"));
        assert!(percent("5e-2").is_none());
        let styles = r#"<styleSheet><numFmts><numFmt numFmtId="164" formatCode="0.000%"/></numFmts><cellStyleXfs><xf numFmtId="10"/></cellStyleXfs><cellXfs><xf/><xf numFmtId="9"/><xf numFmtId="10"/><xf numFmtId="164"/><xf numFmtId="14"/></cellXfs></styleSheet>"#;
        assert_eq!(
            formats(Some(styles)),
            Ok(vec![
                Format::Number,
                Format::Percent,
                Format::Percent,
                Format::Percent,
                Format::Other
            ])
        );
        assert_eq!(custom("0.0\"%\""), Format::Other);
        assert_eq!(custom("0,"), Format::Other);
    }
}
