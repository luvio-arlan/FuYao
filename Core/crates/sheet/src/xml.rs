use crate::{Error, Result};
use quick_xml::{
    Reader, XmlVersion,
    events::{BytesStart, Event},
};

pub fn attr(tag: &BytesStart<'_>, name: &str) -> Result<Option<String>> {
    let mut value = None;
    for a in tag.attributes() {
        let a = a.map_err(|_| Error::Xml)?;
        if a.key.local_name().into_inner() == name {
            if value.is_some() {
                return Err(Error::Xml);
            }
            value = Some(
                a.normalized_value(XmlVersion::Implicit1_0)
                    .map_err(|_| Error::Xml)?
                    .into_owned(),
            );
        }
    }
    Ok(value)
}

pub fn required(tag: &BytesStart<'_>, name: &str) -> Result<String> {
    attr(tag, name)?.filter(|v| !v.is_empty()).ok_or(Error::Xml)
}

pub fn flag(tag: &BytesStart<'_>, name: &str) -> Result<bool> {
    match attr(tag, name)?.as_deref() {
        Some("1" | "true" | "on") => Ok(true),
        Some("0" | "false" | "off") | None => Ok(false),
        _ => Err(Error::Xml),
    }
}

pub fn prefix(tag: &BytesStart<'_>) -> Result<String> {
    let s = tag.name().0;
    let Some((ns, _)) = s.split_once(':') else {
        return Ok(String::new());
    };
    if ns.len() > 48
        || !ns
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return Err(Error::Xml);
    }
    Ok(format!("{ns}:"))
}

pub fn text(e: &Event<'_>, buf: &mut String) -> Result<()> {
    match e {
        Event::Text(t) => buf.push_str(t),
        Event::CData(c) => buf.push_str(c),
        Event::GeneralRef(r) => {
            let c = match &**r {
                "amp" => '&',
                "lt" => '<',
                "gt" => '>',
                "quot" => '"',
                "apos" => '\'',
                _ => r
                    .resolve_char_ref()
                    .map_err(|_| Error::Xml)?
                    .ok_or(Error::Xml)?,
            };
            buf.push(c);
        }
        _ => {}
    }
    if buf.len() > 131_072 {
        return Err(Error::Limit);
    }
    Ok(())
}

pub fn walk<'a>(
    s: &'a str,
    mut visit: impl FnMut(Event<'a>, usize, usize) -> Result<()>,
) -> Result<()> {
    let xml = s.strip_prefix('\u{feff}').unwrap_or(s);
    let offset = s.len() - xml.len();
    let mut r = Reader::from_str(xml);
    r.config_mut().expand_empty_elements = true;
    let mut depth = 0u32;
    let mut root = false;
    let mut begin = offset;
    loop {
        let e = r.read_event().map_err(|_| Error::Xml)?;
        match &e {
            Event::Eof => break,
            Event::DocType(_) | Event::PI(_) => return Err(Error::Unsupported),
            Event::Start(tag) => {
                if depth == 0 && root {
                    return Err(Error::Xml);
                }
                if depth > 96 || tag.len() > 131_072 || tag.attributes().take(129).count() > 128 {
                    return Err(Error::Limit);
                }
                depth += 1;
                root = true;
            }
            Event::End(_) => {
                depth = depth.checked_sub(1).ok_or(Error::Xml)?;
            }
            Event::Text(t) if depth == 0 && !t.trim().is_empty() => return Err(Error::Xml),
            _ => {}
        }
        let end = usize::try_from(r.buffer_position()).map_err(|_| Error::Limit)? + offset;
        if begin > end || end > s.len() || !s.is_char_boundary(end) {
            return Err(Error::Xml);
        }
        visit(e, begin, end)?;
        begin = end;
    }
    if depth != 0 || !root {
        return Err(Error::Xml);
    }
    Ok(())
}

/// Concatenate rich-text runs, excluding phonetic annotations.
pub fn shared_strings(s: &str) -> Result<Vec<String>> {
    let mut out = Vec::new();
    let mut value = String::new();
    let (mut item, mut capturing, mut phonetic) = (false, false, false);
    walk(s, |e, _, _| {
        match &e {
            Event::Start(t) => match t.local_name().into_inner() {
                "si" if !item => {
                    item = true;
                    value.clear();
                }
                "si" => return Err(Error::Xml),
                "rPh" => phonetic = true,
                "t" if item && !phonetic => capturing = true,
                _ => {}
            },
            Event::End(t) => match t.local_name().into_inner() {
                "si" => {
                    if out.len() >= crate::MAX_CELLS {
                        return Err(Error::Limit);
                    }
                    out.push(std::mem::take(&mut value));
                    item = false;
                }
                "rPh" => phonetic = false,
                "t" => capturing = false,
                _ => {}
            },
            _ if capturing => text(&e, &mut value)?,
            _ => {}
        }
        Ok(())
    })?;
    Ok(out)
}
