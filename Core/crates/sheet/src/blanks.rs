//! A local, read-only missing-cell check. Count *only* columns under
//! visible, stand-alone text headings, in rows that already contain data.
//! Do not materialize a rectangular sheet, consult formula caches or return
//! any data values. The caller displays the header row used for the count.
use crate::cell::Addr;
use crate::grid::Grid;
use crate::{Error, Result};
use serde::Serialize;
use std::collections::BTreeSet;

const MAX_PROBES: usize = 2_000_000;
const SAMPLE: usize = 128;

#[derive(Debug, Default, PartialEq, Serialize)]
pub struct Summary {
    pub header: u32,
    pub rows: usize,
    pub columns: usize,
    pub count: usize,
    pub sample: Vec<String>,
}

pub fn summarize(grid: &Grid) -> Result<Summary> {
    let (header, headings) = grid.headings()?;
    let columns: Vec<_> = headings.iter().map(|(col, _)| *col).collect();
    let mut rows = BTreeSet::new();
    for (&a, cell) in &grid.cells {
        if a.row > header
            && cell.value.is_some()
            && columns.binary_search(&a.col).is_ok()
            && grid.standalone(a)
        {
            rows.insert(a.row);
        }
    }
    if rows.is_empty() {
        return Err(Error::Table);
    }
    if rows.len().saturating_mul(columns.len()) > MAX_PROBES {
        return Err(Error::Limit);
    }
    let mut result = Summary {
        header,
        rows: rows.len(),
        columns: columns.len(),
        ..Default::default()
    };
    for row in rows {
        for &col in &columns {
            let addr = Addr { row, col };
            if grid.standalone(addr) && grid.value(addr).is_none() {
                result.count += 1;
                if result.sample.len() < SAMPLE {
                    result.sample.push(addr.to_string());
                }
            }
        }
    }
    Ok(result)
}
