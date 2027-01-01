//! One fixed-point computation for the native table and the spreadsheet.
//! Missing or incompatible evidence must never improve a supplier's rank.
use crate::quotes::{Cell, CellState, Column, Issue, Quote, QuoteLine, Row, squash};
use crate::{
    Language, Money, QuoteFacts, QuoteLens, QuoteTable, SortKey, SourceRef, name_matches,
    short_name,
};
use std::collections::{HashMap, HashSet};

pub(crate) struct Computed<'a> {
    pub quote: &'a Quote,
    pub lines: Vec<&'a QuoteLine>,
    pub items: Vec<Option<&'a QuoteLine>>,
    pub goods: Option<Money>,
    pub tax: Option<Money>,
    pub landed: Option<Money>,
    pub uniform_tax: Option<Money>,
    complete: bool,
}

pub(crate) fn item_names(facts: &QuoteFacts, lens: &QuoteLens) -> Vec<(String, String)> {
    let filter: HashSet<_> = lens.only_items.iter().map(|n| squash(n)).collect();
    let mut names = Vec::<(String, String)>::new();
    let mut seen = HashMap::<String, usize>::new();
    for l in facts.quotes.iter().flat_map(|q| &q.lines) {
        let key = squash(&l.item);
        if !filter.is_empty() && !filter.contains(&key) {
            continue;
        }
        if let Some(&index) = seen.get(&key) {
            // A shared column heading must not label "2 bags" as "2 boxes".
            if !l.unit.eq_ignore_ascii_case(&names[index].1) {
                names[index].1.clear()
            }
        } else {
            seen.insert(key, names.len());
            names.push((l.item.clone(), l.unit.clone()));
        }
    }
    for requested in &lens.only_items {
        if seen.insert(squash(requested), names.len()).is_none() {
            names.push((requested.clone(), String::new()));
        }
    }
    names
}

fn net_line(line: &QuoteLine) -> Option<Money> {
    match line.gross {
        Some(value) => value.net_line(line.qty?, line.tax_rate?),
        None => line.price?.times(line.qty?),
    }
}

pub(crate) fn compute<'a>(q: &'a Quote, names: &[(String, String)]) -> Computed<'a> {
    let mut by_name: HashMap<String, Option<&QuoteLine>> = HashMap::with_capacity(q.lines.len());
    for l in &q.lines {
        by_name
            .entry(squash(&l.item))
            .and_modify(|slot| *slot = None)
            .or_insert(Some(l));
    }
    let items: Vec<_> = names
        .iter()
        .map(|(n, _)| by_name.get(&squash(n)).copied().flatten())
        .collect();
    let keys: HashSet<_> = names.iter().map(|(n, _)| squash(n)).collect();
    let lines: Vec<_> = q
        .lines
        .iter()
        .filter(|l| keys.contains(&squash(&l.item)))
        .collect();
    let complete = !items.is_empty()
        && items.iter().all(Option::is_some)
        && !q
            .caveats
            .iter()
            .any(|i| !matches!(i, Issue::MultipleShipping | Issue::UnknownPrice));
    let goods = if complete {
        lines
            .iter()
            .try_fold(Money::ZERO, |acc, l| acc.plus(net_line(l)?))
    } else {
        None
    };
    let uniform_tax = lines.first().and_then(|l| l.tax_rate).filter(|&r| {
        lines
            .iter()
            .all(|l| l.tax_rate == Some(r) && l.gross.is_none())
    });
    let tax = goods.and_then(|g| {
        if let Some(rate) = uniform_tax {
            return g.times(rate);
        }
        lines.iter().try_fold(Money::ZERO, |acc, l| {
            let base = net_line(l)?;
            let value = if let Some(gross) = l.gross {
                let difference = gross.times(l.qty?)?.0.checked_sub(base.0)?;
                if difference < 0 {
                    return None;
                }
                Money(difference)
            } else {
                base.times(l.tax_rate?)?
            };
            acc.plus(value)
        })
    });
    let landed = goods
        .zip(tax)
        .and_then(|(a, b)| a.plus(b))
        .zip(q.shipping)
        .and_then(|(x, s)| x.plus(s));
    Computed {
        quote: q,
        lines,
        items,
        goods,
        tax,
        landed,
        uniform_tax,
        complete,
    }
}

impl Computed<'_> {
    fn value(&self, key: SortKey) -> Option<Money> {
        match key {
            SortKey::UnitPrice
                if self.quote.caveats.is_empty()
                    || self
                        .quote
                        .caveats
                        .iter()
                        .all(|i| matches!(i, Issue::MultipleShipping | Issue::UnknownPrice)) =>
            {
                self.items.first().copied().flatten().and_then(|l| l.price)
            }
            SortKey::Goods => self.goods,
            SortKey::Shipping if self.complete => self.quote.shipping,
            SortKey::Landed => self.landed,
            _ => None,
        }
    }

    fn cells(&self, lang: Language) -> Vec<Cell> {
        let cell = |key: &str, v: Option<Money>, state, refs, formula| Cell {
            key: key.into(),
            text: v.map_or_else(|| lang.pending().into(), Money::display),
            state: if v.is_some() {
                state
            } else {
                CellState::Pending
            },
            refs,
            formula,
        };
        let mut out = Vec::with_capacity(self.items.len() + 4);
        for (i, l) in self.items.iter().enumerate() {
            let key = format!("item{i}");
            if let Some(l) = l {
                let formula = l
                    .gross
                    .zip(l.tax_rate)
                    .map(|(gross, rate)| format!("{} ÷ (1 + {})", gross.display(), rate.percent()));
                out.push(cell(
                    &key,
                    l.price,
                    if l.gross.is_some() {
                        CellState::Derived
                    } else {
                        CellState::Read
                    },
                    vec![l.source.clone()],
                    formula,
                ));
            } else {
                out.push(Cell {
                    key,
                    text: lang.pick("未报价", "No quote").into(),
                    state: CellState::Pending,
                    refs: vec![],
                    formula: None,
                });
            }
        }
        let mut refs: Vec<SourceRef> = self.lines.iter().map(|l| l.source.clone()).collect();
        let goods_formula = self.goods.map(|_| {
            self.lines
                .iter()
                .filter_map(|l| {
                    let qty = l.qty?.quantity();
                    Some(if let Some(gross) = l.gross {
                        format!(
                            "{qty} × {} ÷ (1 + {})",
                            gross.display(),
                            l.tax_rate?.percent()
                        )
                    } else {
                        format!("{qty} × {}", l.price?.display())
                    })
                })
                .collect::<Vec<_>>()
                .join(" + ")
        });
        out.push(cell(
            "goods",
            self.goods,
            CellState::Derived,
            refs.clone(),
            goods_formula,
        ));
        let tax_formula = match (self.tax, self.uniform_tax, self.goods) {
            (Some(_), Some(r), Some(g)) => format!("{} × {}", g.display(), r.percent()),
            (Some(_), _, _) => lang
                .pick("按各品名税率分别计算", "Calculated per item")
                .into(),
            _ => self
                .quote
                .caveats
                .first()
                .map_or_else(
                    || {
                        lang.pick(
                            "缺数量、单价或税率",
                            "Missing quantity, unit price or tax rate",
                        )
                    },
                    |i| i.label(lang),
                )
                .into(),
        };
        out.push(cell(
            "tax",
            self.tax,
            CellState::Derived,
            refs.clone(),
            Some(tax_formula),
        ));
        let q = self.quote;
        let state = if q.shipping_by_user {
            CellState::User
        } else {
            CellState::Read
        };
        let note = q.shipping.is_none().then(|| {
            lang.pick(
                "原文没有给出确定的整单运费",
                "No fixed shipping amount for this order",
            )
            .into()
        });
        out.push(cell(
            "shipping",
            q.shipping,
            state,
            q.shipping_source.iter().cloned().collect(),
            note,
        ));
        refs.extend(q.shipping_source.iter().cloned());
        let formula = match (self.goods, self.tax, q.shipping) {
            (Some(g), Some(t), Some(s)) => Some(format!(
                "{} + {} + {}",
                g.display(),
                t.display(),
                s.display()
            )),
            (Some(g), Some(t), None) => g.plus(t).map(|x| {
                if lang == Language::En {
                    format!("{} before shipping", x.display())
                } else {
                    format!("不含运费为 {}，运费待确认", x.display())
                }
            }),
            _ => Some(
                lang.pick("缺少计算所需的数字", "Missing information for this total")
                    .into(),
            ),
        };
        out.push(cell(
            "landed",
            self.landed,
            CellState::Derived,
            refs,
            formula,
        ));
        out
    }
}

fn incompatibility(rows: &[Computed], sort: SortKey, lang: Language) -> Option<&'static str> {
    let first = rows.first()?;
    if rows.iter().any(|r| {
        r.quote.currency != first.quote.currency || r.quote.caveats.contains(&Issue::MixedCurrency)
    }) {
        return Some(lang.pick(
            "币种不同或未写明，暂不排名。",
            "Currency differs or is missing. No ranking.",
        ));
    }
    for i in 0..first.items.len() {
        let mut known = rows.iter().filter_map(|r| r.items[i]);
        let Some(reference) = known.next() else {
            continue;
        };
        for line in known {
            if !reference.unit.eq_ignore_ascii_case(&line.unit) {
                return Some(lang.pick("计量单位不同，暂不排名。", "Units differ. No ranking."));
            }
            if sort != SortKey::UnitPrice
                && let (Some(a), Some(b)) = (reference.qty, line.qty)
                && a != b
            {
                return Some(lang.pick(
                    "采购数量不同，暂不排名。",
                    "Order quantities differ. No ranking.",
                ));
            }
        }
    }
    None
}

fn columns(items: &[(String, String)], lang: Language) -> Vec<Column> {
    let mut out = Vec::with_capacity(items.len() + 4);
    for (i, (n, u)) in items.iter().enumerate() {
        let unit = lang.pick("单价", "Unit price");
        out.push(Column {
            key: format!("item{i}"),
            label: n.clone(),
            detail: if u.is_empty() {
                unit.into()
            } else {
                format!("{unit} / {u}")
            },
        });
    }
    for (k, label, detail) in [
        (
            "goods",
            lang.pick("货款", "Subtotal"),
            lang.pick("不含税", "Before tax"),
        ),
        ("tax", lang.pick("税额", "Tax"), ""),
        (
            "shipping",
            lang.pick("运费", "Shipping"),
            lang.pick("整单", "Order"),
        ),
        (
            "landed",
            lang.pick("含税到手价", "Total"),
            lang.pick("整单", "Delivered"),
        ),
    ] {
        out.push(Column {
            key: k.into(),
            label: label.into(),
            detail: detail.into(),
        });
    }
    out
}

pub fn project_quotes(facts: &QuoteFacts, lens: &QuoteLens) -> QuoteTable {
    project_quotes_in(facts, lens, Language::Zh)
}

pub fn project_quotes_in(facts: &QuoteFacts, lens: &QuoteLens, lang: Language) -> QuoteTable {
    let items = item_names(facts, lens);
    let mut rows: Vec<_> = facts
        .quotes
        .iter()
        .filter(|q| !lens.exclude.iter().any(|e| name_matches(&q.supplier, e)))
        .map(|q| compute(q, &items))
        .collect();
    let block = incompatibility(&rows, lens.sort, lang);
    let value = |c: &Computed| {
        if block.is_some() {
            None
        } else {
            c.value(lens.sort)
        }
    };
    rows.sort_by(|a, b| {
        match (value(a), value(b)) {
            (Some(x), Some(y)) if lens.descending => y.cmp(&x),
            (Some(x), Some(y)) => x.cmp(&y),
            (Some(_), None) => std::cmp::Ordering::Less,
            (None, Some(_)) => std::cmp::Ordering::Greater,
            (None, None) => std::cmp::Ordering::Equal,
        }
        .then(a.quote.id.cmp(&b.quote.id))
    });

    let mut notes: Vec<String> = facts
        .unreadable
        .iter()
        .map(|n| {
            if lang == Language::En {
                format!("No quote found in {n}")
            } else {
                format!("{n} 里没有读到报价，没有计入")
            }
        })
        .collect();
    if let Some(reason) = block {
        notes.push(reason.into());
    }
    let mut out_rows = Vec::with_capacity(rows.len());
    let mut last = None;
    let mut rank = None;
    for (i, c) in rows.iter().enumerate() {
        let supplier = short_name(&c.quote.supplier);
        for issue in &c.quote.caveats {
            let description = issue.label(lang);
            notes.push(if lang == Language::En {
                format!("{supplier} — {description}")
            } else {
                format!("{supplier}{description}")
            });
        }
        if c.items.iter().any(Option::is_none) && !c.quote.caveats.contains(&Issue::Duplicate) {
            notes.push(if lang == Language::En {
                format!("{supplier} — Missing items. Total pending.")
            } else {
                format!("{supplier}未报齐所有品项，合计待确认")
            });
        }
        if value(c) != last {
            last = value(c);
            rank = last.map(|_| i + 1);
        }
        out_rows.push(Row {
            id: c.quote.id,
            supplier: c.quote.supplier.clone(),
            short: supplier,
            rank,
            currency: c.quote.currency.clone(),
            cells: c.cells(lang),
        });
    }
    let (headline, detail) = if block.is_some() {
        (
            lang.pick("报价暂不可比", "Quotes aren’t comparable").into(),
            String::new(),
        )
    } else {
        headline(&rows, lens, &items, lang)
    };
    QuoteTable {
        headline,
        detail,
        columns: columns(&items, lang),
        rows: out_rows,
        notes,
        lens: lens.clone(),
        pending: rows.iter().filter(|c| c.landed.is_none()).count(),
        sorted_by: match lens.sort {
            SortKey::UnitPrice => "item0",
            SortKey::Goods => "goods",
            SortKey::Shipping => "shipping",
            SortKey::Landed => "landed",
        }
        .into(),
    }
}

fn display_price(m: Money, unit: Option<&str>, lang: Language) -> String {
    let n = m.display();
    match unit {
        Some("CNY") if lang == Language::Zh => format!("{n} 元"),
        Some("$" | "¥") => format!("{}{n}", unit.unwrap_or("")),
        Some(code) => format!("{code} {n}"),
        None => n,
    }
}

fn headline(
    rows: &[Computed],
    lens: &QuoteLens,
    items: &[(String, String)],
    lang: Language,
) -> (String, String) {
    let mut known: Vec<_> = rows
        .iter()
        .filter_map(|c| c.value(lens.sort).map(|v| (v, c)))
        .collect();
    if lens.descending {
        known.reverse()
    }
    let Some(&(price, best)) = known.first() else {
        return (
            lang.pick("还没有能比较的报价", "No comparable quotes yet")
                .into(),
            lang.pick(
                "补齐缺失的数字后就能排名。",
                "Fill in the missing figures to compare.",
            )
            .into(),
        );
    };
    let winners: Vec<_> = known
        .iter()
        .take_while(|(v, _)| *v == price)
        .map(|(_, c)| short_name(&c.quote.supplier))
        .collect();
    let name = winners.join(lang.pick("、", ", "));
    let unit = best.quote.currency.as_deref();
    let shown = display_price(price, unit, lang);
    // Every supplier named in a tie must win each item to support a
    // basket-wide headline. Checking only the first gives order-dependent claims.
    let consistent = lens.sort != SortKey::UnitPrice
        || known.iter().take(winners.len()).all(|(_, winner)| {
            known.iter().all(|(_, other)| {
                winner.items.iter().zip(&other.items).all(|(a,b)|
                    matches!((a.and_then(|l|l.price), b.and_then(|l|l.price)), (Some(x),Some(y)) if x<=y)
                )
            })
        });
    let first = items.first().map_or("", |(n, _)| n.as_str());
    let head = if known.len() == 1 {
        match (lang, lens.sort) {
            (Language::Zh, SortKey::Landed) => format!("{name}到手价，{shown}"),
            (Language::Zh, SortKey::Goods) => format!("{name}货款，{shown}"),
            (Language::Zh, SortKey::Shipping) => format!("{name}运费，{shown}"),
            (Language::Zh, SortKey::UnitPrice) => format!("{name}的{first}单价，{shown}"),
            (Language::En, SortKey::Landed) => format!("{name} · Delivered {shown}"),
            (Language::En, SortKey::Goods) => format!("{name} · Subtotal {shown}"),
            (Language::En, SortKey::Shipping) => format!("{name} · Shipping {shown}"),
            (Language::En, SortKey::UnitPrice) => format!("{name} · {first} {shown} each"),
        }
    } else {
        match (lang, lens.sort) {
            (Language::Zh, SortKey::Landed) => format!("{name}到手价最低，{shown}"),
            (Language::Zh, SortKey::Goods) => format!("{name}货款最低，{shown}"),
            (Language::Zh, SortKey::Shipping) => format!("{name}运费最低，{shown}"),
            (Language::Zh, SortKey::UnitPrice) if consistent => format!("{name}单价最低"),
            (Language::Zh, SortKey::UnitPrice) => format!("{name}的{first}单价最低"),
            (Language::En, SortKey::Landed) => format!("{name} · Lowest delivered total {shown}"),
            (Language::En, SortKey::Goods) => format!("{name} · Lowest subtotal {shown}"),
            (Language::En, SortKey::Shipping) => format!("{name} · Lowest shipping {shown}"),
            (Language::En, SortKey::UnitPrice) if consistent => {
                format!("{name} · Lowest unit price")
            }
            (Language::En, SortKey::UnitPrice) => format!("{name} · Lowest unit price for {first}"),
        }
    };
    let missing: Vec<_> = rows
        .iter()
        .filter(|c| c.value(lens.sort).is_none())
        .collect();
    let detail = if !missing.is_empty() {
        let shipping = matches!(lens.sort, SortKey::Landed | SortKey::Shipping)
            && missing
                .iter()
                .all(|c| c.quote.shipping.is_none() && c.tax.is_some());
        let what = if shipping {
            lang.pick("没写运费", "Shipping unknown")
        } else {
            lang.pick("缺数字", "Incomplete quote")
        };
        let names = missing
            .iter()
            .map(|c| short_name(&c.quote.supplier))
            .collect::<Vec<_>>()
            .join(lang.pick("、", ", "));
        if lang == Language::En {
            format!("{names} — {what}. Excluded from ranking.")
        } else {
            format!("{names}{what}，没有参与排名。")
        }
    } else if !consistent {
        lang.pick(
            "各品项的排名不同，已按第一项单价排序。",
            "Prices vary across items. Sorted by the first item.",
        )
        .into()
    } else if lens.sort == SortKey::UnitPrice {
        lang.pick(
            "单价不含税和运费。",
            "Unit prices exclude tax and shipping.",
        )
        .into()
    } else if winners.len() > 1 {
        lang.pick("最低价相同。", "Tied for the lowest price.")
            .into()
    } else if let Some(&(second, _)) = known.get(1) {
        let diff = display_price(Money(second.0.saturating_sub(price.0)), unit, lang);
        if lang == Language::En {
            format!("{diff} below the next quote.")
        } else {
            format!("比第二名低 {diff}。")
        }
    } else {
        String::new()
    };
    (head, detail)
}
