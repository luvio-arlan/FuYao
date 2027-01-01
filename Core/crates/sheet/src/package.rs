use crate::xml::{self, attr, required};
use crate::{Error, MAX_BYTES, Result};
use quick_xml::events::Event;
use std::collections::{BTreeMap, BTreeSet};
use std::io::{Cursor, Read, Write};
use zip::{CompressionMethod, ZipArchive, ZipWriter, write::SimpleFileOptions};

const EXPANDED: u64 = 64_000_000;
const PART: u64 = 32_000_000;

pub struct Tab {
    pub name: String,
    pub path: String,
}

pub struct Package {
    parts: BTreeMap<String, Vec<u8>>,
    pub visible: Vec<Tab>,
    pub strings: Vec<String>,
    styles: Option<String>,
}

fn safe_path(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 512
        && !name.contains(['\\', ':', '\0'])
        && !name.chars().any(char::is_control)
        && name.split('/').all(|s| !matches!(s, "" | "." | ".."))
}

fn unsupported(path: &str) -> bool {
    path.ends_with(".bin")
        || [
            "xl/vba",
            "xl/macrosheets/",
            "xl/activex/",
            "xl/embeddings/",
            "xl/connections.xml",
            "xl/querytables/",
            "xl/externallinks/",
            "_xmlsignatures/",
            "customui/",
        ]
        .iter()
        .any(|prefix| path.starts_with(prefix))
}

fn extract(bytes: &[u8]) -> Result<BTreeMap<String, Vec<u8>>> {
    if bytes.len() > MAX_BYTES {
        return Err(Error::Limit);
    }
    let mut zip = ZipArchive::new(Cursor::new(bytes)).map_err(|_| Error::Workbook)?;
    if zip.len() > 1024 {
        return Err(Error::Limit);
    }
    let mut parts = BTreeMap::new();
    let mut seen = BTreeSet::new();
    let mut remaining = EXPANDED;
    for i in 0..zip.len() {
        let part = zip.by_index(i).map_err(|_| Error::Workbook)?;
        if part.is_dir() {
            continue;
        }
        let name = part.name().to_owned();
        let lower = name.to_ascii_lowercase();
        if !safe_path(&name)
            || !seen.insert(lower.clone())
            || part.is_symlink()
            || part.encrypted()
            || !matches!(
                part.compression(),
                CompressionMethod::Stored | CompressionMethod::Deflated
            )
            || unsupported(&lower)
        {
            return Err(Error::Unsupported);
        }
        let size = part.size();
        if size > PART || size > remaining {
            return Err(Error::Limit);
        }
        remaining -= size;
        let mut data = Vec::new();
        part.take(size + 1)
            .read_to_end(&mut data)
            .map_err(|_| Error::Workbook)?;
        if data.len() as u64 != size {
            return Err(Error::Workbook);
        }
        if lower.ends_with(".rels") {
            let rels = std::str::from_utf8(&data).map_err(|_| Error::Xml)?;
            xml::walk(rels, |event, _, _| {
                if let Event::Start(t) = event
                    && t.local_name().into_inner() == "Relationship"
                {
                    let target = required(&t, "Target")?;
                    if attr(&t, "TargetMode")?.is_some_and(|m| !m.eq_ignore_ascii_case("internal"))
                        || target.contains([':', '\\'])
                        || target.starts_with("//")
                    {
                        return Err(Error::External);
                    }
                }
                Ok(())
            })?;
        }
        if lower == "[content_types].xml" {
            let types = std::str::from_utf8(&data)
                .map_err(|_| Error::Xml)?
                .to_ascii_lowercase();
            if types.contains("macroenabled")
                || types.contains("vbaproject")
                || types.contains("macrosheet")
            {
                return Err(Error::Unsupported);
            }
        }
        parts.insert(name, data);
    }
    Ok(parts)
}

impl Package {
    pub fn open(bytes: &[u8]) -> Result<Self> {
        let parts = extract(bytes)?;
        let mut book = Self {
            parts,
            visible: Vec::new(),
            strings: Vec::new(),
            styles: None,
        };
        book.part("[Content_Types].xml")?;
        let mut mapping = BTreeMap::new();
        let mut strings = None;
        let mut styles = None;
        xml::walk(book.part("xl/_rels/workbook.xml.rels")?, |e, _, _| {
            if let Event::Start(t) = e
                && t.local_name().into_inner() == "Relationship"
            {
                let kind = required(&t, "Type")?;
                let target = required(&t, "Target")?;
                let name = if let Some(path) = target.strip_prefix('/') {
                    path.to_string()
                } else {
                    format!("xl/{target}")
                };
                if !safe_path(&name) {
                    return Err(Error::Workbook);
                }
                if kind.ends_with("/worksheet") {
                    if mapping.insert(required(&t, "Id")?, name).is_some() {
                        return Err(Error::Workbook);
                    }
                } else if kind.ends_with("/sharedStrings") {
                    strings = Some(name);
                } else if kind.ends_with("/styles") && styles.replace(name).is_some() {
                    return Err(Error::Workbook);
                }
            }
            Ok(())
        })?;
        let mut visible = Vec::new();
        let mut names = BTreeSet::new();
        let mut paths = BTreeSet::new();
        xml::walk(book.part("xl/workbook.xml")?, |e, _, _| {
            if let Event::Start(t) = e
                && t.local_name().into_inner() == "sheet"
            {
                let name = required(&t, "name")?;
                if name.trim().is_empty()
                    || name.len() > 128
                    || name.chars().any(char::is_control)
                    || !names.insert(name.to_lowercase())
                {
                    return Err(Error::Workbook);
                }
                let Some(path) = mapping.get(&required(&t, "id")?) else {
                    return Ok(());
                };
                if !paths.insert(path.clone()) {
                    return Err(Error::Workbook);
                }
                if attr(&t, "state")?.as_deref().unwrap_or("visible") == "visible" {
                    visible.push(Tab {
                        name,
                        path: path.clone(),
                    });
                }
            }
            Ok(())
        })?;
        if visible.is_empty() {
            return Err(Error::Sheet);
        }
        if visible.len() > 128 {
            return Err(Error::Limit);
        }
        book.visible = visible;
        book.styles = styles;
        if let Some(path) = strings {
            book.strings = xml::shared_strings(book.part(&path)?)?;
        }
        Ok(book)
    }

    pub fn part(&self, path: &str) -> Result<&str> {
        std::str::from_utf8(self.parts.get(path).ok_or(Error::Workbook)?).map_err(|_| Error::Xml)
    }

    pub fn styles(&self) -> Result<Option<&str>> {
        self.styles
            .as_deref()
            .map(|path| self.part(path))
            .transpose()
    }

    pub fn tab(&self, sheet: Option<&str>) -> Result<&Tab> {
        // Selecting by position silently corrupts plausible, identically keyed tabs.
        match sheet {
            Some(name) => self.visible.iter().find(|tab| tab.name == name),
            None if self.visible.len() == 1 => self.visible.first(),
            None => None,
        }
        .ok_or(Error::Sheet)
    }

    pub fn render(&self, path: &str, edited: &[u8]) -> Result<Vec<u8>> {
        if edited.len() as u64 > PART {
            return Err(Error::Limit);
        }
        let mut out = ZipWriter::new(Cursor::new(Vec::new()));
        let opt = SimpleFileOptions::default()
            .compression_method(CompressionMethod::Deflated)
            .compression_level(Some(3));
        for (name, data) in &self.parts {
            out.start_file(name, opt).map_err(|_| Error::Workbook)?;
            out.write_all(if path == name { edited } else { data })
                .map_err(|_| Error::Workbook)?;
        }
        let bytes = out.finish().map_err(|_| Error::Workbook)?.into_inner();
        if bytes.len() > MAX_BYTES {
            return Err(Error::Limit);
        }
        Ok(bytes)
    }
}
