//! Splice new or empty cells into the original worksheet without rebuilding its
//! unknown elements, formulas, fonts, drawings or other parts of the package.
use crate::cell::{Addr, Scalar};
use crate::grid::{Grid, Span};
use crate::{Error, Result};
use std::collections::BTreeMap;
use std::fmt::Write;
use std::ops::Bound::{Excluded, Unbounded};
use std::ops::Range;

#[derive(Default)]
pub struct Plan {
    pub values: BTreeMap<Addr, (Scalar, Option<String>)>,
    bytes: usize,
}

impl Plan {
    pub fn add(&mut self, addr: Addr, value: Scalar, source: Option<String>) -> Result<()> {
        if self.values.len() >= crate::MAX_EDITS {
            return Err(Error::Limit);
        }
        value.validate()?;
        self.bytes += value.as_str().len();
        if self.bytes > 2_000_000 {
            return Err(Error::Limit);
        }
        if self.values.insert(addr, (value, source)).is_some() {
            return Err(Error::Duplicate);
        }
        Ok(())
    }
}

type Patch = (Range<usize>, String);

fn expand_empty(xml: &str, span: Span, inner: String) -> Result<Patch> {
    let tag = xml
        .get(span.start..span.end)
        .and_then(|s| s.strip_suffix("/>"))
        .ok_or(Error::Xml)?;
    let name = tag
        .strip_prefix('<')
        .and_then(|s| s.split_ascii_whitespace().next())
        .ok_or(Error::Xml)?;
    Ok((span.start..span.end, format!("{tag}>{inner}</{name}>")))
}

pub fn apply(xml: &str, grid: &Grid, plan: &Plan) -> Result<String> {
    let mut patches = Vec::new();
    let prefix = &grid.namespace;
    let mut rows: BTreeMap<u32, String> = BTreeMap::new();
    let mut area = grid.dimension;
    for (&addr, (v, _)) in &plan.values {
        grid.check(addr)?;
        let cell = grid.cells.get(&addr);
        let content = v.xml(addr, prefix, cell.and_then(|c| c.style));
        if let Some((range, _)) = &mut area {
            range.include(addr);
        }
        if let Some(c) = cell {
            patches.push((c.span.start..c.span.end, content));
            continue;
        }
        if let Some(row) = grid.rows.get(&addr.row)
            && row.close < row.end
        {
            let next = grid
                .cells
                .range((Excluded(addr), Unbounded))
                .next()
                .filter(|(a, _)| a.row == addr.row);
            let at = if let Some((_, c)) = next {
                c.span.start
            } else {
                grid.cells
                    .range(..addr)
                    .next_back()
                    .filter(|(a, _)| a.row == addr.row)
                    .map_or(row.close, |(_, c)| c.span.end)
            };
            patches.push((at..at, content));
        } else {
            rows.entry(addr.row).or_default().push_str(&content);
        }
    }
    let mut fresh = String::new();
    for (row, inner) in rows {
        if let Some(span) = grid.rows.get(&row) {
            patches.push(expand_empty(xml, *span, inner)?);
            continue;
        }
        let data = format!(r#"<{prefix}row r="{row}">{inner}</{prefix}row>"#);
        if grid.data.close == grid.data.end {
            fresh.push_str(&data);
        } else {
            let at = grid
                .rows
                .range(row..)
                .next()
                .map_or(grid.data.close, |(_, s)| s.start);
            patches.push((at..at, data));
        }
    }
    if !fresh.is_empty() {
        patches.push(expand_empty(xml, grid.data, fresh)?);
    }
    if let (Some((old, _)), Some((new, span))) = (grid.dimension, area)
        && (old.0 != new.0 || old.1 != new.1)
    {
        let mut tag = String::new();
        write!(tag, r#"<{prefix}dimension ref="{}:{}"/>"#, new.0, new.1).map_err(|_| Error::Xml)?;
        patches.push((span.start..span.end, tag));
    }
    // Stable sort preserves row/column order for adjacent inserts at one offset.
    patches.sort_by_key(|(r, _)| (r.start, r.end));
    let mut result = String::with_capacity(xml.len());
    let mut pos = 0;
    for (r, insert) in patches {
        result.push_str(xml.get(pos..r.start).ok_or(Error::Xml)?);
        result.push_str(&insert);
        pos = r.end;
    }
    result.push_str(xml.get(pos..).ok_or(Error::Xml)?);
    Ok(result)
}

pub fn verify(before: &Grid, after: &Grid, plan: &Plan) -> Result<()> {
    for (&addr, (v, _)) in &plan.values {
        if after.value(addr) != Some(v) {
            return Err(Error::Verification);
        }
    }
    for (&addr, cell) in &before.cells {
        let next = after.cells.get(&addr).ok_or(Error::Verification)?;
        if cell.style != next.style
            || (!plan.values.contains_key(&addr) && cell.value != next.value)
        {
            return Err(Error::Verification);
        }
    }
    let added = plan
        .values
        .keys()
        .filter(|a| !before.cells.contains_key(a))
        .count();
    if after.cells.len() != before.cells.len() + added {
        return Err(Error::Verification);
    }
    Ok(())
}
