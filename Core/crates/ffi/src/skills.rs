//! 技能入口：一问一答，不持有状态。

use super::FuyaSheetResult;

use fuyaevidence::{
    Language, Material, QuoteLens, TodoLens, UserFact, project_quotes_in, project_todos_in,
    read_quotes, read_todos, render_quotes, render_todos,
};
use fuyafastpath::{Context, Scope, parse, resolve};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Request {
    Parse {
        text: String,
        #[serde(default)]
        context: Box<Context>,
    },
    Resolve {
        text: String,
        #[serde(default)]
        context: Box<Context>,
        #[serde(default)]
        previous: Scope,
    },
    CompletionGoal {
        text: String,
    },
    VoiceDraft {
        text: String,
    },
    MatchRow {
        label: String,
        within: String,
        labels: Vec<String>,
        groups: Vec<Vec<String>>,
    },
    MatchControls {
        queries: Vec<String>,
        labels: Vec<String>,
        fields: bool,
    },
    FixedAmount {
        value: String,
    },
    Quotes {
        materials: Vec<Material>,
        #[serde(default)]
        user: Vec<UserFact>,
        #[serde(default)]
        lens: QuoteLens,
        /// 为真时附带 .xlsx 字节。
        #[serde(default)]
        export: bool,
        #[serde(default)]
        language: Language,
    },
    Todos {
        materials: Vec<Material>,
        #[serde(default)]
        lens: TodoLens,
        #[serde(default)]
        export: bool,
        #[serde(default)]
        language: Language,
    },
}

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write;
    bytes
        .iter()
        .fold(String::with_capacity(bytes.len() * 2), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        })
}

pub(crate) const MAX_REQUEST: usize = 32 * 1024 * 1024;
const LIMIT: &str = "reportLimit";
type Output = Result<(String, Vec<u8>), &'static str>;

pub(crate) fn call(input: &str) -> String {
    match serde_json::from_str::<Request>(input) {
        Err(e) => json!({ "error": e.to_string() }).to_string(),
        Ok(r @ (Request::Quotes { .. } | Request::Todos { .. })) => match report(r, true) {
            Ok((s, _)) => s,
            Err(e) => json!({"error":e}).to_string(),
        },
        Ok(r) => json!({ "ok": run(r) }).to_string(),
    }
}

fn run(r: Request) -> Value {
    match r {
        Request::Resolve {
            text,
            context,
            previous,
        } => json!(resolve(&text, &context, previous)),
        Request::Parse { text, context } => json!(parse(&text, &context)),
        Request::CompletionGoal { text } => json!(fuyafastpath::completion_goal(&text)),
        Request::VoiceDraft { text } => json!(fuyafastpath::voice_draft(&text)),
        Request::MatchRow {
            label,
            within,
            labels,
            groups,
        } => json!(fuyacontrol::match_row(&label, &within, &labels, &groups)),
        Request::MatchControls {
            queries,
            labels,
            fields,
        } => json!(fuyacontrol::match_controls(&queries, &labels, fields)),
        Request::FixedAmount { value } => {
            json!({"amount":fuyaevidence::Money::parse(&value).map(fuyaevidence::Money::plain)})
        }
        Request::Quotes { .. } | Request::Todos { .. } => Value::Null,
    }
}

fn validate(materials: &[Material]) -> Result<(), &'static str> {
    if materials.len() > 128
        || materials.iter().map(|m| m.text.len()).sum::<usize>() > 16 * 1024 * 1024
    {
        return Err(LIMIT);
    }
    let mut lines = 0;
    for m in materials {
        if m.name.len() > 1024 {
            return Err(LIMIT);
        }
        for line in m.text.lines() {
            lines += 1;
            if lines > 100_000 || line.len() > 32_768 {
                return Err(LIMIT);
            }
        }
    }
    Ok(())
}

// An item's name appears across the supplier matrix, a meeting title is
// repeated for each task, and source filenames are repeated in the audit log.
// Charge for these expansions before projecting or building XML.
fn charge(budget: &mut usize, bytes: usize) -> Result<(), &'static str> {
    *budget = budget.checked_sub(bytes).ok_or(LIMIT)?;
    Ok(())
}

fn encode(view: impl Serialize, bytes: Option<Vec<u8>>, legacy: bool) -> Output {
    #[derive(Serialize)]
    struct Reply<T> {
        ok: T,
    }
    #[derive(Serialize)]
    struct WithFile<T> {
        #[serde(flatten)]
        view: T,
        file: Option<String>,
    }
    if bytes.as_ref().is_some_and(|b| b.len() > 20_000_000) {
        return Err(LIMIT);
    }
    let (json, data) = if legacy {
        let ok = WithFile {
            view,
            file: bytes.as_deref().map(hex),
        };
        (serde_json::to_string(&Reply { ok }), vec![])
    } else {
        (
            serde_json::to_string(&Reply { ok: view }),
            bytes.unwrap_or_default(),
        )
    };
    Ok((json.map_err(|_| "internal")?, data))
}

fn report(r: Request, legacy: bool) -> Output {
    let mut budget = 8 * 1024 * 1024;
    match r {
        Request::Quotes {
            materials,
            user,
            lens,
            export,
            language,
        } => {
            validate(&materials)?;
            if user.len() > 128
                || user
                    .iter()
                    .any(|v| v.subject.len() > 1024 || v.value.len() > 128)
                || lens.exclude.len() > 128
                || lens.only_items.len() > 1024
                || lens
                    .only_items
                    .iter()
                    .chain(&lens.exclude)
                    .any(|s| s.len() > 1024)
            {
                return Err(LIMIT);
            }
            let facts = read_quotes(&materials, &user);
            let mut seen = std::collections::HashSet::new();
            let mut items: Vec<&str> = Vec::new();
            let n = facts.quotes.len();
            for q in &facts.quotes {
                if q.supplier.len() > 1024 || q.lines.len() > 1024 {
                    return Err(LIMIT);
                }
                let place_len = materials.get(q.id).map_or(0, |m| m.name.len());
                for l in &q.lines {
                    charge(
                        &mut budget,
                        q.supplier.len() + place_len + l.source.excerpt.len(),
                    )?;
                    if seen.insert(l.item.as_str()) {
                        items.push(&l.item);
                        charge(&mut budget, n * (l.item.len() + l.unit.len()))?;
                    }
                }
            }
            for i in &lens.only_items {
                if seen.insert(i.as_str()) {
                    charge(&mut budget, n * i.len())?;
                }
            }
            if seen.len() > 1024 || seen.len() * n > 20_000 {
                return Err(LIMIT);
            }

            #[derive(Serialize)]
            #[serde(rename_all = "camelCase")]
            struct View<'a> {
                table: fuyaevidence::QuoteTable,
                suppliers: Vec<&'a str>,
                items: Vec<&'a str>,
                missing_shipping: Vec<&'a str>,
            }
            let table = project_quotes_in(&facts, &lens, language);
            let bytes = export.then(|| render_quotes(&materials, &facts, &table, language));
            encode(
                View {
                    table,
                    suppliers: facts.quotes.iter().map(|q| q.supplier.as_str()).collect(),
                    items,
                    missing_shipping: facts
                        .quotes
                        .iter()
                        .filter(|q| q.shipping.is_none())
                        .map(|q| q.supplier.as_str())
                        .collect(),
                },
                bytes,
                legacy,
            )
        }
        Request::Todos {
            materials,
            lens,
            export,
            language,
        } => {
            validate(&materials)?;
            if lens.only_owners.len() > 1024 || lens.only_owners.iter().any(|s| s.len() > 1024) {
                return Err(LIMIT);
            }
            let facts = read_todos(&materials);
            if facts.todos.len() > 10_000 {
                return Err(LIMIT);
            }
            for task in &facts.todos {
                let meeting = facts
                    .meetings
                    .get(task.meeting)
                    .map_or(0, |m| m.title.len());
                let name = task
                    .source
                    .file
                    .and_then(|i| materials.get(i))
                    .map_or(0, |m| m.name.len());
                charge(&mut budget, meeting + name + task.source.excerpt.len())?;
            }
            #[derive(Serialize)]
            struct View {
                list: fuyaevidence::TodoList,
            }
            let list = project_todos_in(&facts, &lens, language);
            let bytes = export.then(|| render_todos(&materials, &list, language));
            encode(View { list }, bytes, legacy)
        }
        _ => Err("invalidReport"),
    }
}

/// A report and optional raw XLSX/DOCX share the lifetime and deallocator of
/// the sheet API. The JSON contains only the projected view, including refs.
///
/// # Safety
/// For 1..=MAX_REQUEST, a non-null input must be readable for len bytes until
/// this call returns. Pass the returned structure once to fuya_sheet_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_report_call(ptr: *const u8, len: usize) -> FuyaSheetResult {
    let result = std::panic::catch_unwind(|| {
        if len > MAX_REQUEST {
            return Err(LIMIT);
        }
        if ptr.is_null() || len == 0 {
            return Err("invalidReport");
        }
        // SAFETY: Checked length and nullability, borrowed for this call.
        let input = unsafe { std::slice::from_raw_parts(ptr, len) };
        report(
            serde_json::from_slice(input).map_err(|_| "invalidReport")?,
            false,
        )
    })
    .unwrap_or(Err("internal"));
    match result {
        Ok((json, data)) => FuyaSheetResult::new(json, data),
        Err(e) => FuyaSheetResult::new(json!({"error":e}).to_string(), vec![]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn completion_never_uses_the_model_as_the_source_of_a_goal() -> Result<(), serde_json::Error> {
        for (text, expected) in [
            (
                "在留言板里以北岸为题存一份草稿",
                json!({"kind":"draft","window":"留言板","fields":[{"label":"标题","text":"北岸"}]}),
            ),
            (
                "请以「001 Blue」为题保存草稿",
                json!({"kind":"draft","fields":[{"label":"标题","text":"001 Blue"}]}),
            ),
            (
                "Save a draft titled “Quarter 2”.",
                json!({"kind":"draft","fields":[{"label":"Title","text":"Quarter 2"}]}),
            ),
            (
                "工号填入「00042」，先不要提交。",
                json!({"kind":"fields","fields":[{"label":"工号","text":"00042"}]}),
            ),
            (
                "Open https://example.org/Case?q=One",
                json!({"kind":"url","url":"https://example.org/Case?q=One"}),
            ),
            (
                "在留言板里以北岸为题存一份草稿，再发给小李",
                json!({"kind":"unresolved"}),
            ),
            (
                "Save a draft titled A and send it",
                json!({"kind":"unresolved"}),
            ),
            ("替我把这份草稿发出去", json!({"kind":"unresolved"})),
            ("如何保存草稿？", json!({"kind":"answer"})),
            ("What is a draft?", json!({"kind":"answer"})),
        ] {
            let request =
                json!({"op":"completionGoal","text":text,"summary":"Saved","title":"ignored"});
            let result: Value = serde_json::from_str(&call(&request.to_string()))?;
            assert_eq!(result["ok"], expected, "{text}: {result}");
        }
        Ok(())
    }
}
