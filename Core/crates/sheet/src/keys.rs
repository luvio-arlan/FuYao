//! Read-only key suggestions. Index existing cells once per sheet, avoiding
//! a full join for every candidate. Suggestions are never automatic edits.
//! The actual join revalidates keys against the selected, unchanged files.
use crate::cell::Scalar;
use crate::grid::Grid;
use crate::{Error, Result};
use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet};

struct Column<'a> {
    name: &'a str,
    col: u32,
    usable: bool,
    ids: BTreeSet<&'a str>,
}

fn columns(grid: &Grid) -> Result<BTreeMap<String, Column<'_>>> {
    let (row, headings) = grid.headings()?;
    let mut columns = BTreeMap::new();
    let mut by_col = BTreeMap::new();
    for (col, name) in headings {
        let key = name.to_lowercase();
        let usable =
            key.len() <= 256 && name.chars().count() <= 64 && !name.chars().any(char::is_control);
        let entry = Column {
            name,
            col,
            usable,
            ids: BTreeSet::new(),
        };
        by_col.insert(col, key.clone());
        if columns.insert(key, entry).is_some() {
            return Err(Error::Header);
        }
    }
    for (&a, cell) in &grid.cells {
        let Some(value) = &cell.value else { continue };
        if a.row == row || !grid.standalone(a) {
            continue;
        }
        // The join requires a unique occurrence of the key heading within
        // the first 80 rows, not just within the guessed header row.
        if a.row <= 80
            && let Scalar::Text(text) = value
            && let Some(duplicate) = columns.get_mut(&text.trim().to_lowercase())
        {
            duplicate.usable = false;
        }
        if a.row < row {
            continue;
        }
        let Some(entry) = by_col.get(&a.col).and_then(|name| columns.get_mut(name)) else {
            continue;
        };
        if !entry.usable {
            continue;
        }
        match value {
            Scalar::Text(s) | Scalar::Numeric(s) => {
                let id = s.trim();
                if !id.is_empty() && !entry.ids.insert(id) {
                    entry.usable = false;
                    entry.ids.clear();
                }
            }
            _ => entry.usable = false,
        }
    }
    Ok(columns)
}

pub fn shared(target: &Grid, source: &Grid) -> Result<Vec<String>> {
    let dest = columns(target)?;
    let src = columns(source)?;
    let mut common = 0;
    let mut keys = Vec::new();
    for (name, left) in &dest {
        let Some(right) = src.get(name) else { continue };
        common += 1;
        if !(left.usable && right.usable) {
            continue;
        }
        let overlap = left.ids.intersection(&right.ids).count();
        if overlap > 0 {
            keys.push((Reverse(overlap), left.col, left.name.to_owned()));
        }
    }
    if common < 2 {
        return Err(Error::Header);
    }
    if keys.len() > 128 {
        return Err(Error::Limit);
    }
    keys.sort_unstable();
    Ok(keys.into_iter().map(|(_, _, name)| name).collect())
}
