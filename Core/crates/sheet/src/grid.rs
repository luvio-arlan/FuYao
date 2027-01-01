use crate::cell::{Addr, Area, COLS, ROWS, Scalar};
use crate::xml::{self, attr, flag, required};
use crate::{Error, MAX_CELLS, Result};
use quick_xml::events::{BytesStart, Event};
use std::collections::{BTreeMap, BTreeSet};

/// Offsets into the validated original XML. An empty XML element has a synthetic
/// end event at the same byte position. Edits never search/replace cell text.
#[derive(Clone, Copy, Default)]
pub struct Span {
    pub start: usize,
    pub close: usize,
    pub end: usize,
}

impl Span {
    pub fn start(start: usize) -> Self {
        Self {
            start,
            ..Self::default()
        }
    }
    pub fn finish(&mut self, close: usize, end: usize) {
        self.close = close;
        self.end = end;
    }
}

#[derive(Default)]
pub struct Cell {
    pub value: Option<Scalar>,
    pub style: Option<u32>,
    pub span: Span,
}

#[derive(Default)]
pub struct Grid {
    pub cells: BTreeMap<Addr, Cell>,
    pub rows: BTreeMap<u32, Span>,
    pub data: Span,
    pub namespace: String,
    pub dimension: Option<(Area, Span)>,
    pub protected: bool,
    hidden_rows: BTreeSet<u32>,
    hidden_cols: BTreeSet<u32>,
    blocked: crate::regions::Regions,
}

#[derive(Default)]
struct Reading {
    addr: Option<Addr>,
    kind: String,
    s: String,
    capture: bool,
    phonetic: bool,
    cell: Cell,
}

impl Reading {
    fn begin(tag: &BytesStart<'_>, offset: usize, row: u32, col: u32) -> Result<Self> {
        let addr = match attr(tag, "r")? {
            Some(s) => s.parse::<Addr>()?,
            None => Addr::new(row, col + 1)?,
        };
        if addr.row != row || addr.col <= col {
            return Err(Error::Xml);
        }
        let style = attr(tag, "s")?
            .map(|s| s.parse().map_err(|_| Error::Xml))
            .transpose()?;
        let metadata = attr(tag, "cm")?.is_some() || attr(tag, "vm")?.is_some();
        Ok(Self {
            addr: Some(addr),
            kind: attr(tag, "t")?.unwrap_or_default(),
            cell: Cell {
                span: Span::start(offset),
                style,
                value: metadata.then_some(Scalar::Unsupported),
            },
            ..Self::default()
        })
    }

    fn finish(mut self, strings: &[String], close: usize, end: usize) -> Result<(Addr, Cell)> {
        self.cell.span.finish(close, end);
        if !self.s.is_empty() && self.cell.value.is_none() {
            self.cell.value = Some(match self.kind.as_str() {
                "s" => {
                    let index: usize = self.s.trim().parse().map_err(|_| Error::Xml)?;
                    Scalar::Text(strings.get(index).ok_or(Error::Xml)?.clone())
                }
                "b" if self.s == "0" || self.s == "1" => Scalar::Boolean(self.s == "1"),
                "" | "n" if self.s.parse::<f64>().is_ok_and(f64::is_finite) => {
                    Scalar::Numeric(self.s)
                }
                "inlineStr" | "str" => Scalar::Text(self.s),
                _ => Scalar::Unsupported,
            });
        }
        Ok((self.addr.ok_or(Error::Xml)?, self.cell))
    }
}

#[derive(Default)]
struct Parsing {
    blocked: Vec<Area>,
    row: Option<u32>,
    prev: u32,
    col: u32,
    cell: Option<Reading>,
    in_data: bool,
    hidden_width: u32,
    bytes: usize,
}

impl Parsing {
    fn start(&mut self, tag: &BytesStart<'_>, i: usize, g: &mut Grid) -> Result<()> {
        let name = tag.local_name().into_inner();
        match name {
            "sheetData" => {
                if self.in_data || g.data.end != 0 {
                    return Err(Error::Xml);
                }
                self.in_data = true;
                g.data = Span::start(i);
                g.namespace = xml::prefix(tag)?;
            }
            "row" if self.in_data => {
                let row = attr(tag, "r")?
                    .map(|s| s.parse::<u32>().map_err(|_| Error::Xml))
                    .transpose()?
                    .unwrap_or(self.prev + 1);
                if self.row.is_some() || row <= self.prev || row > ROWS {
                    return Err(Error::Xml);
                }
                if g.rows.len() >= MAX_CELLS {
                    return Err(Error::Limit);
                }
                g.rows.insert(row, Span::start(i));
                if flag(tag, "hidden")? || attr(tag, "ht")?.as_deref() == Some("0") {
                    g.hidden_rows.insert(row);
                }
                self.row = Some(row);
                self.prev = row;
                self.col = 0;
            }
            "c" if self.in_data => {
                if self.cell.is_some() {
                    return Err(Error::Xml);
                }
                self.cell = Some(Reading::begin(
                    tag,
                    i,
                    self.row.ok_or(Error::Xml)?,
                    self.col,
                )?);
            }
            "v" | "t" | "rPh" | "f" | "extLst" => {
                if let Some(c) = &mut self.cell {
                    match name {
                        "t" | "v" => c.capture = !c.phonetic,
                        "rPh" => c.phonetic = true,
                        "f" => {
                            c.cell.value = Some(Scalar::Formula);
                            if let Some(range) = attr(tag, "ref")? {
                                self.blocked.push(Area::parse(&range)?);
                            }
                        }
                        _ => c.cell.value = Some(Scalar::Unsupported),
                    }
                }
            }
            "dimension" if !self.in_data => {
                if let Some(range) = attr(tag, "ref")? {
                    if g.dimension.is_some() {
                        return Err(Error::Xml);
                    }
                    g.dimension = Some((Area::parse(&range)?, Span::start(i)));
                }
            }
            "col"
                if !self.in_data
                    && (flag(tag, "hidden")? || attr(tag, "width")?.as_deref() == Some("0")) =>
            {
                let a = required(tag, "min")?
                    .parse::<u32>()
                    .map_err(|_| Error::Xml)?;
                let b = required(tag, "max")?
                    .parse::<u32>()
                    .map_err(|_| Error::Xml)?;
                if a == 0 || a > b || b > COLS {
                    return Err(Error::Xml);
                }
                self.hidden_width += b - a + 1;
                if self.hidden_width > COLS * 2 {
                    return Err(Error::Limit);
                }
                g.hidden_cols.extend(a..=b);
            }
            "sheetProtection" | "protectedRanges" => g.protected = true,
            "mergeCell" => self.blocked.push(Area::parse(&required(tag, "ref")?)?),
            _ => {}
        }
        if self.blocked.len() > 8_192 {
            return Err(Error::Limit);
        }
        Ok(())
    }

    fn end(
        &mut self,
        name: &str,
        i: usize,
        j: usize,
        g: &mut Grid,
        strings: &[String],
    ) -> Result<()> {
        match name {
            "sheetData" => {
                if self.row.is_some() || self.cell.is_some() {
                    return Err(Error::Xml);
                }
                self.in_data = false;
                g.data.finish(i, j);
            }
            "dimension" => {
                if let Some((_, span)) = &mut g.dimension {
                    span.finish(i, j);
                }
            }
            "row" if self.in_data => {
                let row = self.row.take().ok_or(Error::Xml)?;
                g.rows.get_mut(&row).ok_or(Error::Xml)?.finish(i, j);
            }
            "c" if self.in_data => {
                if g.cells.len() >= MAX_CELLS {
                    return Err(Error::Limit);
                }
                let (a, cell) = self.cell.take().ok_or(Error::Xml)?.finish(strings, i, j)?;
                self.col = a.col;
                self.bytes += cell.value.as_ref().map_or(0, |v| v.as_str().len());
                if self.bytes > 16_000_000 {
                    return Err(Error::Limit);
                }
                g.cells.insert(a, cell);
            }
            "t" | "v" | "rPh" => {
                if let Some(c) = &mut self.cell {
                    if name == "rPh" {
                        c.phonetic = false;
                    } else {
                        c.capture = false;
                    }
                }
            }
            _ => {}
        }
        Ok(())
    }
}

impl Grid {
    pub fn parse(s: &str, strings: &[String]) -> Result<Self> {
        let mut g = Grid::default();
        let mut p = Parsing::default();
        xml::walk(s, |e, i, j| {
            match &e {
                Event::Start(t) => p.start(t, i, &mut g)?,
                Event::End(t) => p.end(t.local_name().into_inner(), i, j, &mut g, strings)?,
                _ => {
                    if let Some(c) = &mut p.cell
                        && c.capture
                    {
                        xml::text(&e, &mut c.s)?;
                    }
                }
            }
            Ok(())
        })?;
        g.blocked = crate::regions::Regions::build(p.blocked);
        if g.data.end == 0 {
            return Err(Error::Workbook);
        }
        Ok(g)
    }

    /// The first visible row with at least two literal, independent headings.
    /// Sparse rows cost only their existing cells. Never follow a cached formula.
    pub fn headings(&self) -> Result<(u32, Vec<(u32, &str)>)> {
        let mut row = 0;
        let mut headings = Vec::new();
        for (&addr, cell) in self.cells.iter().take_while(|(a, _)| a.row <= 80) {
            if row != addr.row {
                if headings.len() >= 2 {
                    break;
                }
                headings.clear();
                row = addr.row;
            }
            if let Some(Scalar::Text(text)) = &cell.value
                && !text.trim().is_empty()
                && self.standalone(addr)
            {
                headings.push((addr.col, text.trim()));
            }
        }
        if headings.len() < 2 {
            return Err(Error::Header);
        }
        Ok((row, headings))
    }

    pub fn visible(&self, a: Addr) -> bool {
        !self.hidden_rows.contains(&a.row) && !self.hidden_cols.contains(&a.col)
    }

    pub fn standalone(&self, a: Addr) -> bool {
        self.visible(a) && !self.blocked.contains(a)
    }

    pub fn check(&self, a: Addr) -> Result<()> {
        if self.protected {
            return Err(Error::Protected);
        }
        if !self.visible(a) {
            return Err(Error::Hidden);
        }
        if self.value(a).is_some() {
            return Err(Error::Occupied);
        }
        if self.blocked.contains(a) {
            return Err(Error::Merged);
        }
        Ok(())
    }

    pub fn value(&self, a: Addr) -> Option<&Scalar> {
        self.cells.get(&a).and_then(|c| c.value.as_ref())
    }

    pub fn delimited(data: &[u8], delimiter: u8) -> Result<Self> {
        if data.len() > crate::MAX_BYTES {
            return Err(Error::Limit);
        }
        let mut g = Self::default();
        let mut reader = csv::ReaderBuilder::new()
            .has_headers(false)
            .delimiter(delimiter)
            .flexible(true)
            .from_reader(data);
        let mut cells = 0;
        for (r, record) in reader.records().enumerate() {
            let row = u32::try_from(r + 1).map_err(|_| Error::Limit)?;
            let record = record.map_err(|_| Error::Table)?;
            cells += record.len();
            if cells > MAX_CELLS {
                return Err(Error::Limit);
            }
            for (col, s) in record.iter().enumerate() {
                let a = Addr::new(row, u32::try_from(col + 1).map_err(|_| Error::Limit)?)?;
                if !s.is_empty() {
                    g.cells.insert(
                        a,
                        Cell {
                            value: Some(Scalar::Text(s.replace("\r\n", "\n").replace('\r', "\n"))),
                            ..Cell::default()
                        },
                    );
                }
            }
        }
        Ok(g)
    }
}
