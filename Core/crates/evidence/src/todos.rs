//! 会议待办：只收「行动项」，决定与风险不混入，但会说明略过了多少。

use serde::{Deserialize, Serialize};

use crate::{CalendarDay, Language, Material, SourceRef, en_count};
use std::collections::HashMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Todo {
    pub id: usize,
    pub text: String,
    pub owner: Option<String>,
    pub due: Option<CalendarDay>,
    pub meeting: usize,
    pub source: SourceRef,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Meeting {
    pub title: String,
    pub date: Option<CalendarDay>,
    pub source: SourceRef,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoFacts {
    pub meetings: Vec<Meeting>,
    pub todos: Vec<Todo>,
    pub skipped_decisions: usize,
    pub skipped_risks: usize,
    pub unreadable: Vec<String>,
}

fn tagged<'a>(body: &'a str, tags: &[&str]) -> Option<&'a str> {
    let (key, value) = body.split_once(['：', ':'])?;
    tags.iter()
        .any(|t| key.trim().eq_ignore_ascii_case(t))
        .then(|| value.trim())
}

const ACTIONS: &[&str] = &[
    "行动项",
    "待办",
    "待办事项",
    "todo",
    "to-do",
    "to do",
    "action",
    "action item",
    "task",
];
const DECISIONS: &[&str] = &[
    "决定",
    "决议",
    "结论",
    "decision",
    "decisions",
    "resolution",
];
const RISKS: &[&str] = &["风险", "问题", "risk", "risks", "issue", "issues"];

/// A word like “owner” or “负责人” can be part of the task itself. Only an
/// explicit field label followed by a colon delimits metadata.
fn task(rest: &str) -> (&str, Option<String>, Option<CalendarDay>) {
    let mut markers = Vec::new();
    for (colon, mark) in rest.match_indices([':', '：']) {
        let left = rest[..colon].trim_end();
        for (tag, owner) in [
            ("负责人", true),
            ("owner", true),
            ("assignee", true),
            ("assigned to", true),
            ("截止日期", false),
            ("截止时间", false),
            ("截止", false),
            ("due date", false),
            ("due", false),
            ("deadline", false),
        ] {
            let Some(pos) = left.len().checked_sub(tag.len()) else {
                continue;
            };
            if !left.get(pos..).is_some_and(|s| s.eq_ignore_ascii_case(tag)) {
                continue;
            }
            if tag.is_ascii() && left[..pos].ends_with(char::is_alphanumeric) {
                continue;
            }
            markers.push((pos, colon + mark.len(), owner, !tag.is_ascii()));
            break;
        }
    }
    let trim = |s: &str| {
        s.trim_end_matches(|c: char| c.is_whitespace() || "。.;；|，,·–—".contains(c))
            .len()
    };
    let end = markers.first().map_or(rest.len(), |m| m.0);
    let text = rest[..trim(&rest[..end])].trim_start();
    let mut owner = None;
    let mut due = None;
    let mut who_seen = false;
    let mut when_seen = false;
    for (i, &(_, start, who, chinese)) in markers.iter().enumerate() {
        let end = markers.get(i + 1).map_or(rest.len(), |m| m.0);
        let raw = &rest[start..end];
        let value = raw[..trim(raw)].trim();
        if who {
            let value = value
                .split(['。', '；', ';', '|', '，'])
                .next()
                .unwrap_or("")
                .trim();
            let pending = [
                "",
                "-",
                "?",
                "n/a",
                "tbc",
                "tbd",
                "unassigned",
                "unknown",
                "待定",
                "待确认",
                "未定",
            ];
            owner = (!who_seen && !pending.iter().any(|s| s.eq_ignore_ascii_case(value)))
                .then(|| value.to_owned());
            who_seen = true;
        } else {
            due = if when_seen {
                None
            } else {
                CalendarDay::parse(value, chinese)
            };
            when_seen = true;
        }
    }
    (text, owner, due)
}

fn heading(t: &str) -> Option<&str> {
    let h = t
        .strip_prefix("### ")
        .or_else(|| t.strip_prefix("## "))
        .or_else(|| t.strip_prefix("# "))?;
    Some(h.trim().trim_end_matches([':', '：']).trim_end())
}

pub fn read_todos(materials: &[Material]) -> TodoFacts {
    let mut f = TodoFacts::default();
    for (file, m) in materials.iter().enumerate() {
        let before = f.todos.len();
        let mut meeting: Option<usize> = None;
        let mut collecting = false;
        for (n, line) in m.text.lines().enumerate() {
            let t = line.trim();
            let src = || SourceRef::new(file, n, line);
            if let Some(h) = heading(t) {
                collecting = ACTIONS
                    .iter()
                    .chain(["action items", "tasks", "todos", "to-dos"].iter())
                    .any(|a| h.eq_ignore_ascii_case(a));
                if collecting
                    || DECISIONS
                        .iter()
                        .chain(RISKS)
                        .any(|s| h.eq_ignore_ascii_case(s))
                {
                    continue;
                }
                let title = h.split_once('·').map_or(h, |(_, t)| t).trim().to_owned();
                meeting = Some(f.meetings.len());
                f.meetings.push(Meeting {
                    title,
                    date: None,
                    source: src(),
                });
                continue;
            }
            if let Some(d) = tagged(t, &["日期", "date", "meeting date"]) {
                if let Some(mt) = meeting.and_then(|i| f.meetings.get_mut(i)) {
                    mt.date = CalendarDay::parse(d, t.starts_with("日期"));
                }
                continue;
            }
            let bullet = ["- ", "* ", "•", "·", "+ "]
                .iter()
                .find_map(|b| t.strip_prefix(b));
            let body = bullet.unwrap_or(t).trim();
            if ["[x]", "[X]", "☑", "✅"]
                .iter()
                .any(|b| body.starts_with(b))
            {
                continue;
            }
            let unchecked = body.strip_prefix("[ ]").or_else(|| body.strip_prefix('☐'));
            let body = unchecked.unwrap_or(body).trim();
            if tagged(body, DECISIONS).is_some() {
                f.skipped_decisions += 1;
                continue;
            }
            if tagged(body, RISKS).is_some() {
                f.skipped_risks += 1;
                continue;
            }
            let Some(rest) = tagged(body, ACTIONS).or_else(|| {
                (unchecked.is_some() || collecting && bullet.is_some()).then_some(body)
            }) else {
                continue;
            };
            let (text, owner, due) = task(rest);
            if text.is_empty() {
                continue;
            }
            let meeting = *meeting.get_or_insert_with(|| {
                f.meetings.push(Meeting {
                    title: m.name.clone(),
                    date: None,
                    source: SourceRef::new(file, 0, ""),
                });
                f.meetings.len() - 1
            });
            f.todos.push(Todo {
                id: f.todos.len(),
                text: text.to_owned(),
                owner,
                due,
                meeting,
                source: src(),
            });
        }
        if f.todos.len() == before {
            f.unreadable.push(m.name.clone());
        }
    }
    f
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GroupBy {
    #[default]
    Meeting,
    Owner,
    Due,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct TodoLens {
    pub group: GroupBy,
    pub only_owners: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoItem {
    pub id: usize,
    pub text: String,
    pub owner: Option<String>,
    pub due: Option<String>,
    pub meeting: String,
    pub source: SourceRef,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoGroup {
    pub title: String,
    pub detail: String,
    pub items: Vec<TodoItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoList {
    pub headline: String,
    pub detail: String,
    pub groups: Vec<TodoGroup>,
    pub total: usize,
    pub pending: usize,
    pub owners: Vec<String>,
    pub notes: Vec<String>,
    pub lens: TodoLens,
}

pub fn project_todos(f: &TodoFacts, lens: &TodoLens) -> TodoList {
    project_todos_in(f, lens, Language::Zh)
}

pub fn project_todos_in(f: &TodoFacts, lens: &TodoLens, lang: Language) -> TodoList {
    let show = |d: CalendarDay| d.display(lang);
    let mut owner_index = HashMap::new();
    let mut owners: Vec<String> = Vec::new();
    for o in f.todos.iter().filter_map(|t| t.owner.as_deref()) {
        owner_index.entry(o).or_insert_with(|| {
            owners.push(o.to_owned());
            owners.len() - 1
        });
    }
    let mut picked: Vec<&Todo> = f
        .todos
        .iter()
        .filter(|t| {
            lens.only_owners.is_empty()
                || t.owner
                    .as_ref()
                    .is_some_and(|o| lens.only_owners.contains(o))
        })
        .collect();
    let meeting = |t: &Todo| f.meetings.get(t.meeting);
    let last = (u16::MAX, 0, 0);
    match lens.group {
        GroupBy::Meeting => picked.sort_by_key(|t| {
            (
                meeting(t)
                    .and_then(|m| m.date)
                    .map(CalendarDay::key)
                    .unwrap_or(last),
                t.id,
            )
        }),
        GroupBy::Owner => picked.sort_by_key(|t| {
            let o = t
                .owner
                .as_ref()
                .and_then(|o| owner_index.get(o.as_str()).copied());
            (
                o.unwrap_or(usize::MAX),
                t.due.map(CalendarDay::key).unwrap_or(last),
                t.id,
            )
        }),
        GroupBy::Due => picked.sort_by_key(|t| (t.due.map(CalendarDay::key).unwrap_or(last), t.id)),
    }
    let mut groups: Vec<TodoGroup> = Vec::new();
    for t in &picked {
        let m = meeting(t);
        let title = match lens.group {
            GroupBy::Meeting => m.map_or_else(String::new, |m| m.title.clone()),
            GroupBy::Owner => t
                .owner
                .clone()
                .unwrap_or_else(|| lang.pick("负责人待确认", "Unassigned").into()),
            GroupBy::Due => t
                .due
                .map_or_else(|| lang.pick("截止日期待确认", "No due date").into(), show),
        };
        let detail = match lens.group {
            GroupBy::Meeting => m.and_then(|m| m.date).map(show).unwrap_or_default(),
            _ => String::new(),
        };
        let item = TodoItem {
            id: t.id,
            text: t.text.clone(),
            owner: t.owner.clone(),
            due: t.due.map(show),
            meeting: m.map_or_else(String::new, |m| m.title.clone()),
            source: t.source.clone(),
        };
        match groups.last_mut() {
            Some(g) if g.title == title && g.detail == detail => g.items.push(item),
            _ => groups.push(TodoGroup {
                title,
                detail,
                items: vec![item],
            }),
        }
    }
    let total = picked.len();
    let mut meetings: Vec<usize> = picked.iter().map(|t| t.meeting).collect();
    meetings.sort_unstable();
    meetings.dedup();
    let who = if lens.only_owners.is_empty() {
        String::new()
    } else {
        lens.only_owners.join(lang.pick("、", ", "))
    };
    let headline = if total == 0 {
        lang.pick("没有找到待办", "No tasks found").to_owned()
    } else if lang == Language::En {
        let tasks = en_count(total, "task");
        if who.is_empty() {
            format!("{tasks} from {}", en_count(meetings.len(), "meeting"))
        } else {
            format!("{tasks} for {who}")
        }
    } else if who.is_empty() {
        format!("{total} 条待办，来自 {} 场会议", meetings.len())
    } else {
        format!("{who}有 {total} 条待办")
    };
    let first = picked
        .iter()
        .filter_map(|t| t.due.map(|d| (d, *t)))
        .min_by_key(|(d, t)| (d.key(), t.id));
    let mixed_years = picked
        .iter()
        .any(|t| t.due.is_some_and(|d| d.year.is_some()))
        && picked
            .iter()
            .any(|t| t.due.is_some_and(|d| d.year.is_none()));
    let detail = if mixed_years {
        lang.pick(
            "部分日期未写年份，按有年份和无年份分别排序。",
            "Dates without a year are listed separately.",
        )
        .to_owned()
    } else {
        first.map_or_else(String::new, |(d, t)| {
            if lang == Language::En {
                format!("Earliest due date · {} — {}", show(d), t.text)
            } else {
                format!("最早一条 {}到期：{}。", show(d), t.text)
            }
        })
    };
    let mut notes = Vec::new();
    if f.skipped_decisions + f.skipped_risks > 0 {
        notes.push(if lang == Language::En {
            format!(
                "Excluded {} and {}",
                en_count(f.skipped_decisions, "decision"),
                en_count(f.skipped_risks, "risk")
            )
        } else {
            format!(
                "{} 条决定和 {} 条风险不是待办，没有收进来",
                f.skipped_decisions, f.skipped_risks
            )
        });
    }
    let loose = picked
        .iter()
        .filter(|t| t.owner.is_none() || t.due.is_none())
        .count();
    if loose > 0 {
        notes.push(if lang == Language::En {
            format!("{} missing an owner or due date", en_count(loose, "task"))
        } else {
            format!("{loose} 条缺负责人或截止日期，已标为待确认")
        });
    }
    notes.extend(f.unreadable.iter().map(|n| {
        if lang == Language::En {
            format!("No tasks found in {n}")
        } else {
            format!("{n} 里没有读到待办")
        }
    }));
    TodoList {
        headline,
        detail,
        groups,
        total,
        pending: loose,
        owners,
        notes,
        lens: lens.clone(),
    }
}
