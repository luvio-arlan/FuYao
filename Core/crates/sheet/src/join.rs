//! A keyed fill is a join on explicit identities, never on visual row order.
//! Iterate existing cells only. A sparse sheet with far-apart addresses does
//! not allocate a rectangular matrix or force a row-by-column scan.
use crate::cell::{Addr, Scalar};
use crate::grid::Grid;
use crate::patch::Plan;
use crate::{Error, Result, Stats};
use std::collections::BTreeMap;

struct Table<'a> {
    cols: BTreeMap<String, u32>,
    rows: BTreeMap<&'a str, u32>,
}

impl<'a> Table<'a> {
    fn read(g: &'a Grid, key: &str) -> Result<Self> {
        let key = key.trim().to_lowercase();
        if key.is_empty() || key.len() > 256 {
            return Err(Error::Key);
        }
        let mut matches = g
            .cells
            .iter()
            .take_while(|(a, _)| a.row <= 80)
            .filter(|(a, c)| {
                g.standalone(**a)
                    && matches!(&c.value,Some(Scalar::Text(s)) if s.trim().to_lowercase()==key)
            });
        let (&header, _) = matches.next().ok_or(Error::Key)?;
        if matches.next().is_some() {
            return Err(Error::Ambiguous);
        }
        let mut cols = BTreeMap::new();
        let mut rows = BTreeMap::new();
        for (&a, c) in &g.cells {
            if !g.standalone(a) {
                continue;
            }
            if a.row == header.row
                && a.col != header.col
                && let Some(Scalar::Text(s)) = &c.value
            {
                let name = s.trim().to_lowercase();
                if name.is_empty() {
                    continue;
                }
                if cols.insert(name, a.col).is_some() {
                    return Err(Error::Header);
                }
            }
            if a.col != header.col || a.row <= header.row {
                continue;
            }
            let Some(value) = &c.value else {
                continue;
            };
            let id = match value {
                Scalar::Text(s) | Scalar::Numeric(s) => s.trim(),
                _ => return Err(Error::Key),
            };
            if !id.is_empty() && rows.insert(id, a.row).is_some() {
                return Err(Error::Ambiguous);
            }
        }
        if rows.is_empty() {
            return Err(Error::Key);
        }
        Ok(Self { cols, rows })
    }
}

const SAMPLE: usize = 128;

fn unmatched(table: &Table<'_>, other: &Table<'_>) -> Vec<u32> {
    let mut rows: Vec<_> = table
        .rows
        .iter()
        .filter_map(|(id, &row)| (!other.rows.contains_key(id)).then_some(row))
        .collect();
    if rows.len() > SAMPLE {
        rows.select_nth_unstable(SAMPLE);
        rows.truncate(SAMPLE);
        rows.shrink_to_fit();
    }
    rows.sort_unstable();
    rows
}

fn note(cells: &mut Vec<String>, dest: Addr) {
    if cells.len() < SAMPLE {
        cells.push(dest.to_string());
    }
}

pub fn plan(target: &Grid, source: &Grid, key: &str, edits: &mut Plan) -> Result<Stats> {
    if target.protected {
        return Err(Error::Protected);
    }
    let dest = Table::read(target, key)?;
    let src = Table::read(source, key)?;
    let columns = src
        .cols
        .iter()
        .filter_map(|(name, &s)| dest.cols.get(name).map(|&d| (s, d)))
        .collect::<BTreeMap<_, _>>();
    if columns.is_empty() {
        return Err(Error::Header);
    }
    let rows = src
        .rows
        .iter()
        .filter_map(|(id, &s)| dest.rows.get(id).map(|&d| (s, d)))
        .collect::<BTreeMap<_, _>>();
    let mut stats = Stats {
        matched: rows.len(),
        missing: dest.rows.len() - rows.len(),
        unused: src.rows.len() - rows.len(),
        ..Stats::default()
    };
    if stats.missing > 0 {
        stats.missing_rows = unmatched(&dest, &src);
    }
    if stats.unused > 0 {
        stats.unused_rows = unmatched(&src, &dest);
    }
    for (&from, cell) in &source.cells {
        let (Some(&row), Some(&col), Some(value)) =
            (rows.get(&from.row), columns.get(&from.col), &cell.value)
        else {
            continue;
        };
        let to = Addr { row, col };
        match target.check(to) {
            Err(Error::Occupied) => {
                stats.kept += 1;
                note(&mut stats.preserved_cells, to);
            }
            Err(Error::Hidden | Error::Merged) => {
                stats.blocked += 1;
                note(&mut stats.skipped_cells, to);
            }
            Err(e) => return Err(e),
            Ok(()) if !source.standalone(from) || value.validate().is_err() => {
                stats.blocked += 1;
                note(&mut stats.skipped_cells, to);
            }
            Ok(()) => edits.add(to, value.clone(), Some(from.to_string()))?,
        }
    }
    Ok(stats)
}
