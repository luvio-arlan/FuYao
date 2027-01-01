//! 报价：读事实、按口径投影。

use serde::{Deserialize, Serialize};

use crate::quote_fields::{self as fields, Header, labelled, read_header, split_cells};
use crate::{Language, Material, Money, SourceRef, name_matches};
use std::collections::HashSet;

// ───────────── 事实 ─────────────

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuoteLine {
    pub item: String,
    pub unit: String,
    pub qty: Option<Money>,
    /// 不含税单价；原文只给含税价时按税率折算。
    pub price: Option<Money>,
    pub tax_rate: Option<Money>,
    /// Keep an explicitly tax-inclusive source price for accurate totals.
    pub gross: Option<Money>,
    pub source: SourceRef,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Quote {
    pub id: usize,
    pub supplier: String,
    pub supplier_source: SourceRef,
    pub lines: Vec<QuoteLine>,
    pub shipping: Option<Money>,
    /// 缺运费时指向说明缺失的那一行（若原文提到过）。
    pub shipping_source: Option<SourceRef>,
    pub shipping_by_user: bool,
    pub currency: Option<String>,
    pub(crate) caveats: Vec<Issue>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuoteFacts {
    pub quotes: Vec<Quote>,
    /// 读不出报价的材料，如实列出。
    pub unreadable: Vec<String>,
}

/// 用户口头或就地补充的事实。覆盖缺失项，出处记为用户。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UserFact {
    pub subject: String,
    pub value: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) enum Issue {
    Basis,
    MixedCurrency,
    Duplicate,
    AmbiguousLine,
    MultipleSuppliers,
    MultipleShipping,
    UnknownPrice,
}

impl Issue {
    pub(crate) fn label(self, lang: Language) -> &'static str {
        match self {
            Self::Basis => lang.pick("没写单价是否含税", "Tax basis unspecified"),
            Self::MixedCurrency => {
                lang.pick("币种冲突或无法确认", "Currency missing or conflicting")
            }
            Self::Duplicate => lang.pick(
                "有重名品项，请核对规格与数量",
                "Duplicate item names. Check specifications and quantities",
            ),
            Self::AmbiguousLine => lang.pick(
                "部分行的列数或格式不一致",
                "Some rows have inconsistent columns",
            ),
            Self::MultipleSuppliers => lang.pick(
                "一份文件中有多个供应商",
                "Multiple suppliers in a single document",
            ),
            Self::MultipleShipping => {
                lang.pick("有多项运费，无法确定整单金额", "Multiple shipping entries")
            }
            Self::UnknownPrice => {
                lang.pick("部分单价未写明或无法确认", "Some unit prices are unclear")
            }
        }
    }
}

fn flag(issues: &mut Vec<Issue>, issue: Issue) {
    if !issues.contains(&issue) {
        issues.push(issue);
    }
}

fn read_line(
    cells: &[String],
    h: &Header,
    includes: Option<bool>,
    src: SourceRef,
    q: &mut Quote,
) -> Option<QuoteLine> {
    let item = cells.get(h.item)?.trim();
    if [
        "合计",
        "总计",
        "小计",
        "total",
        "subtotal",
        "grand total",
        "tax total",
    ]
    .iter()
    .any(|t| item.eq_ignore_ascii_case(t))
        || cells.iter().all(|s| s.chars().all(|c| ": -".contains(c)))
    {
        return None;
    }
    if item.is_empty() {
        flag(&mut q.caveats, Issue::AmbiguousLine);
        return None;
    }
    let (qty, mut unit) = h
        .qty
        .and_then(|i| cells.get(i))
        .and_then(|s| fields::quantity(s))
        .map_or((None, String::new()), |(n, u)| (Some(n), u));
    if let Some(u) = h.unit.and_then(|i| cells.get(i)).filter(|u| !u.is_empty()) {
        if !unit.is_empty() && !unit.eq_ignore_ascii_case(u) {
            flag(&mut q.caveats, Issue::AmbiguousLine)
        }
        unit.clone_from(u);
    }
    let tax_rate = h
        .tax
        .and_then(|i| cells.get(i))
        .and_then(|s| fields::percent(s));
    let amount = cells.get(h.price).and_then(|s| fields::amount(s));
    if amount.is_none() {
        flag(&mut q.caveats, Issue::UnknownPrice);
    }
    if !fields::combine(&mut q.currency, amount.and_then(|(_, u)| u)) {
        flag(&mut q.caveats, Issue::MixedCurrency)
    }
    let raw = amount.map(|(v, _)| v);
    let gross = if includes == Some(true) { raw } else { None };
    let price = match includes {
        Some(false) => raw,
        Some(true) => raw.zip(tax_rate).and_then(|(v, r)| v.untaxed(r)),
        None => {
            flag(&mut q.caveats, Issue::Basis);
            raw
        }
    };
    Some(QuoteLine {
        item: item.into(),
        unit,
        qty,
        price,
        tax_rate,
        gross,
        source: src,
    })
}

fn read_quote(id: usize, m: &Material) -> Option<Quote> {
    let stem = m.name.rsplit_once('.').map_or(m.name.as_str(), |(s, _)| s);
    let mut q = Quote {
        id,
        supplier: stem.into(),
        supplier_source: SourceRef::new(id, 0, ""),
        lines: Vec::new(),
        shipping: None,
        shipping_source: None,
        shipping_by_user: false,
        caveats: Vec::new(),
        currency: None,
    };
    let tabular = m.text.contains('\t');
    let mut header: Option<Header> = None;
    let mut seen = HashSet::new();
    let mut has_supplier = false;
    let mut shipping_unit = None;
    let stated = match (
        m.text.contains("单价不含税") || m.text.contains("单价均不含税"),
        m.text.contains("单价含税") || m.text.contains("单价已含税"),
    ) {
        (true, false) => Some(false),
        (false, true) => Some(true),
        _ => None,
    };
    for (n, line) in m.text.lines().enumerate() {
        let src = || SourceRef::new(id, n, line);
        if let Some(v) = labelled(
            line,
            &[
                "供应商",
                "报价单位",
                "报价方",
                "卖方",
                "公司名称",
                "supplier",
                "vendor",
                "company",
                "seller",
            ],
        ) {
            if !v.is_empty() {
                if has_supplier && q.supplier != v {
                    flag(&mut q.caveats, Issue::MultipleSuppliers);
                } else {
                    has_supplier = true;
                    q.supplier = v.into();
                    q.supplier_source = src();
                }
            }
            continue;
        }
        if let Some(v) = labelled(line, &["币种", "货币", "currency"]) {
            let unit = fields::currency(v);
            if unit.is_none() || !fields::combine(&mut q.currency, unit) {
                flag(&mut q.caveats, Issue::MixedCurrency)
            }
            continue;
        }
        if let Some(v) = labelled(
            line,
            &[
                "运费",
                "邮费",
                "物流费",
                "配送费",
                "shipping",
                "shipping cost",
                "delivery",
                "delivery fee",
                "freight",
            ],
        ) {
            if q.shipping_source.is_some() {
                q.shipping = None;
                flag(&mut q.caveats, Issue::MultipleShipping);
            } else {
                if let Some((cost, code)) = fields::shipping(v) {
                    q.shipping = Some(cost);
                    shipping_unit = code;
                }
                q.shipping_source = Some(src());
            }
            header = None;
            continue;
        }
        if line.trim().is_empty() {
            if !tabular && !q.lines.is_empty() {
                header = None
            }
            continue;
        }
        if labelled(
            line,
            &["备注", "说明", "notes", "note", "terms", "valid until"],
        )
        .is_some()
        {
            header = None;
            continue;
        }
        let mut cells = split_cells(line);
        if cells.len() >= 2
            && let Some(h) = read_header(&cells)
        {
            if !fields::combine(&mut q.currency, h.currency) {
                flag(&mut q.caveats, Issue::MixedCurrency)
            }
            header = Some(h);
            continue;
        }
        if let Some(h) = &header {
            // Sparse worksheets can omit empty cells at the right edge.
            // A tab marks each interior column, including hidden columns.
            if line.contains('\t') && cells.len() < h.width {
                cells.resize_with(h.width, String::new);
            }
            if cells.len() != h.width {
                // Never shift price/quantity by one if an unquoted comma
                // or an empty field destroyed the column boundaries.
                flag(&mut q.caveats, Issue::AmbiguousLine);
                continue;
            }
            if let Some(l) = read_line(&cells, h, h.price_includes_tax.or(stated), src(), &mut q) {
                if !seen.insert(squash(&l.item)) {
                    flag(&mut q.caveats, Issue::Duplicate)
                }
                q.lines.push(l);
            }
        }
    }
    if !fields::combine(&mut q.currency, shipping_unit) {
        flag(&mut q.caveats, Issue::MixedCurrency);
        q.shipping = None;
    }
    if q.lines
        .iter()
        .all(|l| l.price.is_none() && l.gross.is_none())
    {
        return None;
    }
    if !has_supplier {
        q.supplier_source = SourceRef::new(id, 0, m.text.lines().next().unwrap_or(""));
    }
    Some(q)
}

/// 读出全部报价事实，并叠加用户补充。
pub fn read_quotes(materials: &[Material], user: &[UserFact]) -> QuoteFacts {
    let mut facts = QuoteFacts::default();
    for (id, m) in materials.iter().enumerate() {
        match read_quote(id, m) {
            Some(q) => facts.quotes.push(q),
            None => facts.unreadable.push(m.name.clone()),
        }
    }
    for f in user {
        let Some(v) = Money::parse(&f.value) else {
            continue;
        };
        let exact = facts
            .quotes
            .iter()
            .any(|q| q.supplier.eq_ignore_ascii_case(f.subject.trim()));
        let mut hits = facts.quotes.iter_mut().filter(|q| {
            if exact {
                q.supplier.eq_ignore_ascii_case(f.subject.trim())
            } else {
                name_matches(&q.supplier, &f.subject)
            }
        });
        // 简称指向多家时不猜。
        if let (Some(q), None) = (hits.next(), hits.next()) {
            q.shipping = Some(v);
            q.shipping_by_user = true;
            q.caveats.retain(|i| *i != Issue::MultipleShipping);
            q.shipping_source = Some(SourceRef::user(f.value.clone()));
        }
    }
    facts
}

// ───────────── 口径 ─────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SortKey {
    #[default]
    UnitPrice,
    Goods,
    Shipping,
    Landed,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct QuoteLens {
    pub sort: SortKey,
    pub descending: bool,
    /// 只比较这些品名（空为全部）。
    pub only_items: Vec<String>,
    pub exclude: Vec<String>,
}

// ───────────── 投影 ─────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CellState {
    /// 直接读自原文。
    Read,
    /// 由已核对的事实算出。
    Derived,
    /// 用户补充。
    User,
    /// 缺事实，待确认。
    Pending,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Cell {
    pub key: String,
    pub text: String,
    pub state: CellState,
    pub refs: Vec<SourceRef>,
    /// 算式，逐项可读。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub formula: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Row {
    pub id: usize,
    pub supplier: String,
    pub short: String,
    pub currency: Option<String>,
    pub rank: Option<usize>,
    pub cells: Vec<Cell>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Column {
    pub key: String,
    pub label: String,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuoteTable {
    pub headline: String,
    pub detail: String,
    pub columns: Vec<Column>,
    pub rows: Vec<Row>,
    pub sorted_by: String,
    pub pending: usize,
    pub notes: Vec<String>,
    pub lens: QuoteLens,
}

pub(crate) fn squash(s: &str) -> String {
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}
