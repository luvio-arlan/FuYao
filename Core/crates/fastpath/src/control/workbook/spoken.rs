//! Resolve a short spoken name only within the supplied table basenames.
//! The spoken grammar is anchored at both ends. Unmatched modifiers are
//! neither stripped off nor replaced by a guessed filename or key.

use super::{Command, compound, filename, heading, literal, prefix, split, suffix};

struct Match<'a> {
    source: &'a str,
    target: &'a str,
    key: Option<&'a str>,
}

fn stem(name: &str) -> &str {
    name.rsplit_once('.').map_or(name, |(s, _)| s)
}

fn unique<'a>(mut choices: impl Iterator<Item = &'a String>) -> Option<&'a str> {
    let one = choices.next()?;
    choices.next().is_none().then_some(one)
}

fn resolve<'a>(phrase: &str, tables: &'a [String], target: bool) -> Option<(&'a str, bool)> {
    let name = literal(phrase);
    if name.is_empty() || name.contains(['/', '\\', ':']) || name.starts_with('.') {
        return None;
    }
    let candidates = tables
        .iter()
        .filter(|file| filename(file, target).is_some());
    let matches = |text: &str, file: &str| {
        text.eq_ignore_ascii_case(file) || text.eq_ignore_ascii_case(stem(file))
    };
    let exact = candidates.clone().filter(|file| matches(name, file));
    if let Some(first) = unique(exact.clone()) {
        return Some((first, false));
    }
    if exact.count() > 1 {
        return None;
    }
    // Articles are not removed from literal filenames. Quoting opts out of
    // all linguistic simplification.
    if name != phrase.trim() {
        return None;
    }
    if let Some(short) = prefix(name, &["the ", "这份", "这张"]) {
        return Some((
            unique(candidates.filter(|f| matches(short.trim(), f)))?,
            false,
        ));
    }
    if !target {
        return None;
    }
    let role = prefix(
        name,
        &[
            "本学期的",
            "本学年的",
            "本周的",
            "本月的",
            "本期的",
            "当前的",
            "这次的",
            "今年的",
        ],
    )?;
    if role.chars().count() < 2 || role.contains('.') {
        return None;
    }
    let file = unique(candidates.filter(|file| stem(file).ends_with(role)))?;
    Some((file, true))
}

fn keep_clause(text: &str) -> Option<&str> {
    if let Some((body, qualifier)) = split(text, &["，已有的", "，原有的", "，已填的"])
    {
        let column = suffix(
            qualifier,
            &["请保留", "要保留", "保持不变", "保留", "不要覆盖"],
        )?;
        heading(column)?;
        return Some(body);
    }
    Some(
        suffix(
            text,
            &[
                "，保留已有的内容",
                "，保留已有内容",
                "，已有内容不要覆盖",
                "，不要覆盖已有内容",
                "，只填空白",
                "，只填空白处",
                "，保留原值",
                "，不覆盖原值",
                ". keep existing cells",
                ". keep existing values",
                ". preserve existing values",
                ", keep existing values",
                ", keep existing cells",
                ", only fill blanks",
                ", preserve existing values",
            ],
        )
        .unwrap_or(text)
        .trim(),
    )
}

fn unspecified_column(line: &str) -> bool {
    // Only an explicit statement of missing alignment information is
    // permitted here. A second instruction must stay intact.
    let rest = prefix(
        line,
        &["两份表里", "两张表里", "两份表", "两张表", "我", "还"],
    )
    .unwrap_or(line);
    let Some(rest) = prefix(
        rest,
        &[
            "没有说",
            "没说",
            "没有指定",
            "没指定",
            "未指定",
            "不确定",
            "不知道",
        ],
    ) else {
        return false;
    };
    matches!(
        rest,
        "匹配列"
            | "匹配字段"
            | "用哪一列"
            | "用哪列"
            | "按哪一列"
            | "用哪一列对齐"
            | "用哪列匹配"
            | "按哪一列匹配"
            | "用哪一列匹配"
    )
}

fn chinese(s: &str) -> Option<Match<'_>> {
    let (s, missing) = match s.split_once('。') {
        Some((s, line)) if unspecified_column(line.trim()) => (s, true),
        Some(_) => return None,
        None => (s, false),
    };
    let verbs = &[
        "补充到",
        "补齐到",
        "补全到",
        "匹配到",
        "填写到",
        "填入",
        "填进",
        "填到",
        "补到",
        "补入",
        "写入",
    ];
    let (source, target, key) = if let Some(rest) = prefix(s, &["按照", "按"]) {
        let (key, action) = split(rest, &["把", "将"])?;
        let (from, to) = split(action, verbs)?;
        (from, to, Some(key))
    } else if let Some(rest) = prefix(s, &["把", "将"]) {
        let (from, to) = split(rest, verbs)?;
        let (from, key) = split(from, &["按照", "按"]).map_or((from, None), |(f, k)| (f, Some(k)));
        (from, to, key)
    } else {
        let rest = prefix(s, &["根据", "使用", "用"])?;
        if let Some((from, to)) = split(rest, &["把", "将"]) {
            let template = suffix(to, &["补齐", "补全", "填好", "填完", "填上"])?;
            (from, template, None)
        } else {
            let (from, to) = split(rest, &["补全", "补齐", "填写"])?;
            (from, to, None)
        }
    };
    if missing && key.is_some() {
        return None;
    }
    let source = suffix(
        source.trim(),
        &[
            "里的对应行",
            "中的对应行",
            "的对应行",
            "里的信息",
            "中的信息",
            "的信息",
            "里的数据",
            "中的数据",
            "的数据",
        ],
    )
    .unwrap_or(source);
    let target = suffix(target.trim(), &["里面", "里", "中"]).unwrap_or(target);
    Some(Match {
        source: source.trim(),
        target: target.trim(),
        key,
    })
}

fn english(s: &str) -> Option<Match<'_>> {
    let by = &[" matching on ", " by ", " using the key "];
    let (source, target, key) = if let Some(rest) = prefix(s, &["fill ", "complete "]) {
        let (target, data) = split(rest, &[" from ", " using "])?;
        let (from, key) = split(data, by).map_or((data, None), |(f, k)| (f, Some(k)));
        (from, target, key)
    } else if let Some(rest) = prefix(
        s,
        &["merge rows from ", "match rows from ", "merge data from "],
    ) {
        let (from, destination) = split(rest, &[" into "])?;
        let (to, key) = split(destination, by).map_or((destination, None), |(t, k)| (t, Some(k)));
        (from, to, key)
    } else {
        let (role, rest) = split(s, &[" is "])?;
        let role = prefix(role, &["the ", "my "])?;
        let short = role.to_ascii_lowercase();
        if !matches!(
            short.split_whitespace().next_back()?,
            "form" | "template" | "workbook" | "sheet" | "spreadsheet"
        ) || !role.chars().all(|c| c.is_alphabetic() || c == ' ')
            || role.split_whitespace().count() > 4
        {
            return None;
        }
        let (target, task) = split(rest, &[". match ", ". merge "])?;
        let (noun, data) = split(task, &[" from "])?;
        if !matches!(
            noun.to_ascii_lowercase().as_str(),
            "records"
                | "rows"
                | "students"
                | "attendees"
                | "employees"
                | "contacts"
                | "names"
                | "data"
                | "items"
                | "entries"
                | "orders"
                | "customers"
                | "people"
                | "participants"
        ) {
            return None;
        }
        let (from, key) = split(data, by)?;
        (from, target, Some(key))
    };
    Some(Match {
        source,
        target,
        key,
    })
}

pub(crate) fn attached_match(text: &str, tables: &[String]) -> Option<Command> {
    if tables.len() < 2
        || text.len() > 1024
        || text.contains(['?', '？', ';', '；', '\n'])
        || compound(text)
    {
        return None;
    }
    let text = keep_clause(text.trim_end_matches(['。', '.', '！', '!', ' ']))?;
    let parts = chinese(text).or_else(|| english(text))?;
    let key = match parts.key {
        Some(key) => Some(heading(key)?),
        None => None,
    };
    let (from, verify_from) = resolve(parts.source, tables, false)?;
    let (to, verify_to) = resolve(parts.target, tables, true)?;
    if from.eq_ignore_ascii_case(to) {
        return None;
    }
    Some(Command::MergeSheet {
        key,
        source: Some(from.to_owned()),
        template: Some(to.to_owned()),
        sheet: None,
        source_sheet: None,
        verify_template: verify_from || verify_to,
    })
}
