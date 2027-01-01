//! Worksheet edits are pure functions. There are no paths, network requests,
//! formula evaluation, or ambient file permissions in this crate.
mod blanks;
mod cell;
mod grid;
mod join;
mod keys;
mod package;
mod patch;
mod regions;
mod report_rows;
mod xml;

use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const MAX_BYTES: usize = 20_000_000;
const MAX_CELLS: usize = 200_000;
const MAX_EDITS: usize = 5_000;

#[derive(Debug, Clone, Copy, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Error {
    Workbook,
    Xml,
    Unsupported,
    External,
    Limit,
    Address,
    Value,
    Sheet,
    Table,
    Protected,
    Occupied,
    Hidden,
    Merged,
    Duplicate,
    Header,
    Key,
    Ambiguous,
    NoChanges,
    Verification,
}
type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Input {
    pub cell: String,
    pub value: Value,
}

#[derive(Debug, Deserialize)]
#[serde(
    tag = "op",
    rename_all = "snake_case",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum Request {
    Inspect,
    ReportRows {
        sheet: Option<String>,
    },
    Blanks {
        sheet: Option<String>,
    },
    Keys {
        sheet: Option<String>,
        source_sheet: Option<String>,
        format: String,
    },
    Fill {
        sheet: Option<String>,
        changes: Vec<Input>,
    },
    Match {
        sheet: Option<String>,
        source_sheet: Option<String>,
        key: String,
        format: String,
    },
}

#[derive(Debug, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Report {
    pub text: String,
    /// Display text is a bounded sample. Consumers must not present it as an entire sheet.
    pub preview_truncated: bool,
    pub sheets: Vec<String>,
    pub sheet: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub source_sheet: Option<String>,
    pub changes: Vec<Change>,
    pub stats: Stats,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub blanks: Option<blanks::Summary>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub keys: Option<Vec<String>>,
}

#[derive(Debug, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Stats {
    pub matched: usize,
    pub missing: usize,
    pub unused: usize,
    pub kept: usize,
    pub blocked: usize,
    // Local navigation hints contain coordinates only. Counts above are
    // exact even when the location samples are capped.
    pub missing_rows: Vec<u32>,
    pub unused_rows: Vec<u32>,
    pub preserved_cells: Vec<String>,
    pub skipped_cells: Vec<String>,
}

#[derive(Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    pub cell: String,
    pub value: String,
    pub source: Option<String>,
}

#[derive(Debug)]
pub struct Output {
    pub report: Report,
    pub bytes: Vec<u8>,
}

use crate::grid::Grid;
use crate::package::Package;
use std::fmt::Write;

fn inspect(book: &Package, report: &mut Report) -> Result<()> {
    let mut cells: usize = 0;
    for tab in &book.visible {
        let grid = Grid::parse(book.part(&tab.path)?, &book.strings)?;
        cells += grid.cells.len();
        if cells > MAX_CELLS {
            return Err(Error::Limit);
        }
        let mut row = 0;
        write!(
            report.text,
            "[sheet {:?}{}]",
            tab.name,
            if grid.protected { " protected" } else { "" }
        )
        .map_err(|_| Error::Workbook)?;
        for (&a, c) in &grid.cells {
            if !grid.visible(a) {
                continue;
            }
            let Some(v) = &c.value else {
                continue;
            };
            if report.text.len() >= 300_000 {
                report.preview_truncated = true;
                report.text.push_str("\n[preview truncated]");
                return Ok(());
            }
            if a.row != row {
                report.text.push('\n');
                row = a.row;
            } else {
                report.text.push_str(" | ");
            }
            write!(report.text, "{a}={:?}", v.as_str()).map_err(|_| Error::Workbook)?;
        }
        report.text.push('\n');
    }
    Ok(())
}

fn source_grid(data: &[u8], format: &str, sheet: Option<&str>) -> Result<(Grid, Option<String>)> {
    match format {
        "csv" | "tsv" if sheet.is_some() => Err(Error::Sheet),
        "csv" => Ok((Grid::delimited(data, b',')?, None)),
        "tsv" => Ok((Grid::delimited(data, b'\t')?, None)),
        "xlsx" => {
            let source = Package::open(data)?;
            let tab = source.tab(sheet)?;
            Ok((
                Grid::parse(source.part(&tab.path)?, &source.strings)?,
                Some(tab.name.clone()),
            ))
        }
        _ => Err(Error::Table),
    }
}

pub fn run(req: Request, bytes: &[u8], source: &[u8]) -> Result<Output> {
    let book = Package::open(bytes)?;
    let mut report = Report {
        sheets: book.visible.iter().map(|s| s.name.clone()).collect(),
        ..Report::default()
    };
    let tab = match &req {
        Request::Inspect => {
            inspect(&book, &mut report)?;
            return Ok(Output {
                report,
                bytes: Vec::new(),
            });
        }
        Request::ReportRows { sheet }
        | Request::Blanks { sheet, .. }
        | Request::Keys { sheet, .. }
        | Request::Fill { sheet, .. }
        | Request::Match { sheet, .. } => book.tab(sheet.as_deref())?,
    };
    let xml = book.part(&tab.path)?;
    let grid = Grid::parse(xml, &book.strings)?;
    if matches!(req, Request::ReportRows { .. }) {
        report.text = report_rows::read(&grid, book.styles()?)?;
        report.sheet.clone_from(&tab.name);
        return Ok(Output {
            report,
            bytes: Vec::new(),
        });
    }
    if matches!(req, Request::Blanks { .. }) {
        report.blanks = Some(blanks::summarize(&grid)?);
        report.sheet.clone_from(&tab.name);
        return Ok(Output {
            report,
            bytes: Vec::new(),
        });
    }
    if grid.protected {
        return Err(Error::Protected);
    }
    let mut plan = patch::Plan::default();
    match req {
        Request::Inspect | Request::ReportRows { .. } | Request::Blanks { .. } => {
            return Err(Error::Workbook);
        }
        Request::Keys {
            source_sheet,
            format,
            ..
        } => {
            let (src, resolved) = source_grid(source, &format, source_sheet.as_deref())?;
            report.source_sheet = resolved;
            report.sheet.clone_from(&tab.name);
            report.keys = Some(keys::shared(&grid, &src)?);
            return Ok(Output {
                report,
                bytes: Vec::new(),
            });
        }
        Request::Fill { changes, .. } => {
            for input in changes {
                let a = input.cell.trim().parse()?;
                grid.check(a)?;
                plan.add(a, cell::Scalar::from_value(&input.value)?, None)?;
            }
        }
        Request::Match {
            source_sheet,
            key,
            format,
            ..
        } => {
            let (src, resolved) = source_grid(source, &format, source_sheet.as_deref())?;
            report.source_sheet = resolved;
            report.stats = join::plan(&grid, &src, &key, &mut plan)?;
        }
    }
    if plan.values.is_empty() {
        return Err(Error::NoChanges);
    }
    let edited = patch::apply(xml, &grid, &plan)?;
    let output = book.render(&tab.path, edited.as_bytes())?;
    report.sheet.clone_from(&tab.name);
    let name = tab.path.clone();
    drop(edited);
    drop(book);
    // Reopen the actual ZIP we hand to the platform. Validate all edited values
    // and original cells and styles, not the pre-compression representation.
    let reopened = Package::open(&output)?;
    let output_tab = reopened.tab(Some(&report.sheet))?;
    if output_tab.path != name {
        return Err(Error::Verification);
    }
    let next = Grid::parse(reopened.part(&output_tab.path)?, &reopened.strings)?;
    patch::verify(&grid, &next, &plan)?;
    report.changes = plan
        .values
        .into_iter()
        .map(|(addr, (v, source))| Change {
            cell: addr.to_string(),
            value: v.as_str().to_owned(),
            source,
        })
        .collect();
    Ok(Output {
        report,
        bytes: output,
    })
}
