//! A row match names a literal heading and optionally both attachments. No
//! path, worksheet inference, overwrite, delivery or additional action belongs
//! to this grammar. The host resolves names against the supplied files only.
mod spoken;
use super::{Command, compound, label, literal, prefix, suffix};
pub(crate) use spoken::attached_match;

fn heading(raw: &str) -> Option<String> {
    let key = label(raw)?;
    let lower = key.to_ascii_lowercase();
    if lower.contains([',', '/', '\\', ':', '：'])
        || [
            " and ", " then ", " for ", " where ", " only", " except ", " if ", ". ", ".xlsx",
            ".csv", ".tsv", "覆盖", "删除", "并且", "随后", "再把",
        ]
        .iter()
        .any(|s| lower.contains(s))
    {
        return None;
    }
    Some(key)
}

fn filename(name: &str, workbook: bool) -> Option<String> {
    let name = literal(name);
    if name.len() > 255
        || name.starts_with('.')
        || name.contains(['/', '\\', ':'])
        || name.chars().any(char::is_control)
        || compound(name)
    {
        return None;
    }
    let (stem, ext) = name.rsplit_once('.')?;
    (!stem.trim().is_empty()
        && (ext.eq_ignore_ascii_case("xlsx")
            || (!workbook && ["csv", "tsv"].iter().any(|s| ext.eq_ignore_ascii_case(s)))))
    .then(|| name.to_owned())
}

// Delimiters must follow the file extension. A quoted path, an extra
// instruction or a tab selector on a text file is never silently discarded.
fn attachment(raw: &str, workbook: bool) -> Option<(String, Option<String>)> {
    if let Some(file) = filename(raw, workbook) {
        return Some((file, None));
    }
    let raw = raw.trim();
    let lower = raw.to_ascii_lowercase();
    let end = lower.rfind(".xlsx")? + 5;
    let (file, rest) = raw.split_at(end);
    let file = filename(file, true)?;
    let rest = rest.trim();
    let rest = prefix(rest, &["的工作表", "的", "工作表", "sheet ", "worksheet "])
        .unwrap_or(rest)
        .trim();
    let tab = if let Some(name) = rest.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
        name
    } else {
        let quoted = literal(rest);
        if rest == quoted {
            return None;
        }
        quoted
    };
    if tab.trim().is_empty()
        || tab.len() > 128
        || tab.contains(['[', ']', '/', '\\', ':', '?', '*'])
        || tab.chars().any(char::is_control)
        || compound(tab)
    {
        return None;
    }
    Some((file, Some(tab.to_owned())))
}

fn named(key: &str, from: &str, to: &str) -> Option<Command> {
    let (source, source_sheet) = attachment(from, false)?;
    let (template, sheet) = attachment(to, true)?;
    if source.eq_ignore_ascii_case(&template) {
        return None;
    }
    Some(Command::MergeSheet {
        key: Some(heading(key)?),
        verify_template: false,
        source: Some(source),
        template: Some(template),
        sheet,
        source_sheet,
    })
}

// ASCII case folding preserves byte offsets, including in Unicode filenames.
fn split<'a>(s: &'a str, markers: &[&str]) -> Option<(&'a str, &'a str)> {
    let lower = s.to_ascii_lowercase();
    markers.iter().find_map(|m| {
        let i = lower.find(m)?;
        Some((s[..i].trim(), s[i + m.len()..].trim()))
    })
}

pub(super) fn matching(raw: &str) -> Option<Command> {
    let s = suffix(
        raw,
        &[
            "，保留已有的内容",
            "，保留已有内容",
            "，已有内容不要覆盖",
            "，不要覆盖已有内容",
            "，只填空白",
            "，只填空白处",
            ", keep existing values",
            ", only fill blanks",
            ", preserve existing values",
        ],
    )
    .unwrap_or(raw)
    .trim();
    if let Some(rest) = prefix(s, &["按照", "根据", "按"]) {
        if let Some((key, instruction)) = split(rest, &["把", "将"]) {
            let (from, to) = split(
                instruction,
                &["填入", "填进", "填到", "补到", "补入", "写入"],
            )?;
            let source = suffix(
                from,
                &[
                    "里的对应行",
                    "中的对应行",
                    "里的数据",
                    "中的数据",
                    "的对应行",
                    "的数据",
                ],
            )
            .unwrap_or(from);
            let template = suffix(
                to,
                &["这份登记表", "这份模板", "这张表", "里面", "里", "中"],
            )
            .unwrap_or(to);
            return named(key, source, template);
        }
        let key = suffix(
            rest,
            &[
                "匹配并填写模板",
                "匹配填表",
                "匹配补齐表格",
                "填表",
                "补齐表格",
                "合并表格",
                "填写模板",
                "填写表格",
                "填一下表格",
                "匹配两张表",
            ],
        )?;
        return Some(Command::MergeSheet {
            key: Some(heading(key)?),
            verify_template: false,
            source: None,
            template: None,
            sheet: None,
            source_sheet: None,
        });
    }
    if let Some(key) = prefix(
        s,
        &[
            "match rows by ",
            "fill the sheet by ",
            "fill sheet by ",
            "merge sheets by ",
            "fill the template by ",
            "fill the spreadsheet by ",
        ],
    ) {
        return Some(Command::MergeSheet {
            key: Some(heading(key)?),
            verify_template: false,
            source: None,
            template: None,
            sheet: None,
            source_sheet: None,
        });
    }
    let (template, source, key) = if let Some(rest) = prefix(s, &["fill "]) {
        let (template, other) = split(rest, &[" from ", " using "])?;
        let (source, key) = split(other, &[" matching on ", " by "])?;
        (template, source, key)
    } else {
        let rest = prefix(s, &["merge rows from ", "match rows from "])?;
        let (source, other) = split(rest, &[" into "])?;
        let (template, key) = split(other, &[" matching on ", " by "])?;
        (template, source, key)
    };
    named(key, source, template)
}

/// A leading sheet clause commits the whole list to A1 addresses. Do not
/// reinterpret unknown addresses as accessibility labels in the active app.
pub(super) fn clause(text: &str) -> Option<String> {
    let raw = if let Some(s) = prefix(
        text,
        &["on sheet ", "in sheet ", "on worksheet ", "in worksheet "],
    ) {
        s
    } else {
        let s = prefix(text, &["在", "到"])?.trim();
        let body = suffix(s, &["中", "里", "上"]).unwrap_or(s).trim();
        prefix(body, &["工作表"]).or_else(|| suffix(body, &["工作表"]))?
    };
    let name = label(raw)?;
    (!name.contains(['[', ']', '/', '\\', ':', '?', '*']) && name.len() <= 128).then_some(name)
}

pub(super) fn address(name: &str) -> bool {
    let letters = name.bytes().take_while(u8::is_ascii_alphabetic).count();
    (1..=3).contains(&letters) && {
        let digits = &name[letters..];
        (1..=7).contains(&digits.len())
            && !digits.starts_with('0')
            && digits.bytes().all(|c| c.is_ascii_digit())
    }
}
