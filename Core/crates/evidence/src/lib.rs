//! 证据引擎：**事实不可变，口径可替换**。
//!
//! 材料先被读成事实（facts），每条都带原文出处；用户的说法被读成口径（lens）。
//! 结果 = `project(facts, lens)`，是纯函数。中途改口只换口径，已核对的事实不会丢，也不必重读。
//! 缺失的事实在推导中一路保持缺失，绝不当作零。
//!
//! 无 I/O：文件内容与哈希由平台读取后传入，导出只返回字节。

mod date;
mod export;
mod money;
mod quote_fields;
mod quote_table;
mod quotes;
mod todos;
mod zip;

pub use date::CalendarDay;
pub use export::{quotes_xlsx, render_quotes, render_todos, todos_docx};
pub use money::Money;
pub use quote_table::{project_quotes, project_quotes_in};
pub use quotes::{
    QuoteFacts, QuoteLens, QuoteTable, Row as QuoteRow, SortKey, UserFact, read_quotes,
};
pub use todos::{
    GroupBy, TodoFacts, TodoLens, TodoList, project_todos, project_todos_in, read_todos,
};

use serde::{Deserialize, Serialize};

/// Presentation is explicit on each projection. Facts and the original
/// excerpts are independent of the language used to display them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Language {
    #[default]
    Zh,
    En,
}

impl Language {
    fn pick<'a>(self, zh: &'a str, en: &'a str) -> &'a str {
        match self {
            Self::Zh => zh,
            Self::En => en,
        }
    }
    fn pending(self) -> &'static str {
        self.pick("待确认", "Pending")
    }
}

fn en_count(n: usize, noun: &str) -> String {
    format!("{n} {noun}{}", if n == 1 { "" } else { "s" })
}

/// 平台读入的一份材料。`sha256` 由平台计算，仅用于核对原件未变。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Material {
    pub name: String,
    pub text: String,
}

/// 指回原文的指针。`line` 从 0 计；用户补充的事实没有文件。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceRef {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<usize>,
    pub line: usize,
    pub excerpt: String,
}

impl SourceRef {
    pub(crate) fn new(file: usize, line: usize, excerpt: &str) -> Self {
        Self {
            file: Some(file),
            line,
            excerpt: excerpt.trim().to_owned(),
        }
    }
    pub(crate) fn user(text: String) -> Self {
        Self {
            file: None,
            line: 0,
            excerpt: text,
        }
    }
}

/// 去掉常见公司后缀，用于一句话结论。
pub fn short_name(name: &str) -> String {
    let mut s = name.trim();
    for suffix in [
        "有限责任公司",
        "股份有限公司",
        "有限公司",
        "贸易商行",
        "商行",
        "公司",
    ] {
        if let Some(cut) = s.strip_suffix(suffix)
            && cut.chars().count() >= 2
        {
            s = cut;
            break;
        }
    }
    s.to_owned()
}

/// 用户口中的简称（「青禾」）是否指向这个全名。
pub fn name_matches(full: &str, said: &str) -> bool {
    let said = said.trim();
    (full.eq_ignore_ascii_case(said) && !said.is_empty())
        || (said.chars().count() >= 2
            && full
                .to_ascii_lowercase()
                .contains(&said.to_ascii_lowercase()))
}
