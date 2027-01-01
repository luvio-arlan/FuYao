//! Bounded English grammar for the local, source-backed office tools.
//! The complete utterance must match. A question, additional destination or
//! unparsed instruction never implicitly saves an attachment to disk.
mod named;
use crate::{Command, Context};
use fuyaevidence::{GroupBy, Money, QuoteLens, SortKey, TodoLens};

fn cut<'a>(s: &'a str, phrases: &[&str]) -> Option<&'a str> {
    phrases.iter().find_map(|p| s.strip_prefix(p))
}

fn normalized(text: &str) -> String {
    text.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase()
}

fn only<'a>(names: &'a [String], query: &str) -> Option<&'a String> {
    let mut candidates = names.iter().filter(|name| normalized(name) == query);
    let found = candidates.next()?;
    candidates.next().is_none().then_some(found)
}

fn view_suffix(text: &str) -> &str {
    let text = text.trim_start_matches([',', ' ']);
    let text = text.strip_prefix("and ").unwrap_or(text);
    cut(
        text,
        &[
            "grouped by ",
            "group by ",
            "sort by ",
            "sorted by ",
            "rank by ",
            "by ",
        ],
    )
    .unwrap_or(text)
}

fn by_price(s: &str, mut lens: QuoteLens) -> Option<Command> {
    let s = view_suffix(s);
    if s.is_empty() {
        return None;
    }
    let descending = [" descending", " high to low", " highest first"];
    let ascending = [" ascending", " low to high", " lowest first"];
    let key = descending
        .iter()
        .chain(ascending.iter())
        .find_map(|suffix| s.strip_suffix(suffix))
        .unwrap_or(s);
    lens.descending = descending.iter().any(|t| s.ends_with(t)) || s == "descending";
    lens.sort = match key {
        "unit price" | "unit prices" | "price per item" => SortKey::UnitPrice,
        "subtotal" | "before tax" | "goods" | "goods total" => SortKey::Goods,
        "shipping" | "shipping cost" | "delivery fee" => SortKey::Shipping,
        "total"
        | "total cost"
        | "delivered cost"
        | "total price"
        | "landed cost"
        | "delivered total"
        | "grand total"
        | "total including tax and shipping"
        | "total including delivery and tax"
        | "total cost including delivery and tax"
        | "total cost including tax and shipping" => SortKey::Landed,
        key if lowest_total(key) => SortKey::Landed,
        "descending" | "ascending" => lens.sort,
        _ => return None,
    };
    Some(Command::QuoteLens { lens })
}

fn lowest_total(s: &str) -> bool {
    let s = s.strip_prefix("tell me ").unwrap_or(s);
    let Some(s) = cut(
        s,
        &[
            "which supplier has the lowest ",
            "which vendor has the lowest ",
            "which has the lowest ",
        ],
    ) else {
        return false;
    };
    let Some(qualifier) = cut(
        s,
        &["total cost", "delivered cost", "landed cost", "total price"],
    ) else {
        return false;
    };
    matches!(
        qualifier.trim_start_matches([',', ' ']),
        "" | "including tax and shipping"
            | "including delivery and tax"
            | "including shipping and tax"
            | "including tax and delivery"
    )
}

fn by_owner(s: &str, mut lens: TodoLens) -> Option<Command> {
    lens.group = match view_suffix(s) {
        "meeting" | "meeting date" => GroupBy::Meeting,
        "owner" | "assignee" | "person" => GroupBy::Owner,
        "due date" | "deadline" | "due dates" => GroupBy::Due,
        _ => return None,
    };
    Some(Command::TodoLens { lens })
}

fn shipping(s: &str, ctx: &Context) -> Option<Command> {
    let (supplier, price) = if let Some(rest) = s.strip_prefix("set shipping for ") {
        rest.rsplit_once(" to ")?
    } else if let Some(price) = s.strip_prefix("shipping is ") {
        ("", price)
    } else {
        let (who, value) = s.rsplit_once(" shipping ")?;
        (
            who.trim_end_matches("'s"),
            value.strip_prefix("is ").unwrap_or(value),
        )
    };
    let subject = if supplier.is_empty() {
        let [one] = ctx.missing_shipping.as_slice() else {
            return None;
        };
        only(&ctx.suppliers, &normalized(one))?
    } else {
        only(&ctx.suppliers, supplier)?
    };
    let value = if price == "free" {
        "0"
    } else {
        Money::parse(price)?;
        price
    };
    Some(Command::Fact {
        subject: subject.clone(),
        value: value.replace(',', ""),
    })
}

fn after_noun<'a>(s: &'a str, verbs: &[&str], nouns: &[&str]) -> Option<&'a str> {
    let target = cut(s, verbs)?;
    let target = cut(
        target,
        &[
            "the attached ",
            "these attached ",
            "the ",
            "these ",
            "my ",
            "attached ",
        ],
    )
    .unwrap_or(target);
    let rest = cut(target, nouns)?;
    if !rest.is_empty() && !rest.starts_with([',', ' ']) {
        return None;
    }
    Some(rest)
}

pub(super) fn read(text: &str, ctx: &Context) -> Option<Vec<Command>> {
    named::group(text, ctx)
        .or_else(|| general(text, ctx))
        .or_else(|| named::parse(text, ctx))
}

fn general(text: &str, ctx: &Context) -> Option<Vec<Command>> {
    if text.len() > 1024 || !text.as_bytes().first().is_some_and(u8::is_ascii_alphabetic) {
        return None;
    }
    let phrase = normalized(text.trim_end_matches(['.', '!']));
    let s = phrase.strip_prefix("please ").unwrap_or(&phrase);
    if let Some(rest) = after_noun(
        s,
        &["compare ", "rank "],
        &[
            "supplier quotes",
            "vendor quotes",
            "supplier quotations",
            "quotes",
            "quotations",
            "bids",
        ],
    ) {
        let mut commands = vec![Command::Quotes];
        if !rest.is_empty() {
            commands.push(by_price(rest, QuoteLens::default())?)
        }
        return Some(commands);
    }
    if let Some(rest) = after_noun(
        s,
        &[
            "extract ",
            "collect ",
            "list ",
            "combine ",
            "gather ",
            "summarize ",
        ],
        &[
            "meeting action items",
            "meeting tasks",
            "action items",
            "tasks",
            "to-dos",
            "todos",
        ],
    ) {
        let rest = if let Some(from) = rest.strip_prefix(" from ") {
            let source = cut(
                from,
                &["the attached ", "these ", "the ", "my ", "attached "],
            )
            .unwrap_or(from);
            cut(
                source,
                &[
                    "meeting notes",
                    "meeting minutes",
                    "notes",
                    "minutes",
                    "attachments",
                ],
            )?
        } else {
            rest
        };
        let mut commands = vec![Command::Todos];
        if !rest.is_empty() {
            commands.push(by_owner(rest, TodoLens::default())?)
        }
        return Some(commands);
    }
    let view = [
        "sort by ",
        "rank by ",
        "group by ",
        "sorted by ",
        "grouped by ",
    ]
    .iter()
    .any(|k| s.starts_with(k));
    if let Some(mut lens) = ctx.quote_lens.clone() {
        if view || matches!(s, "ascending" | "descending") {
            return Some(vec![by_price(s, lens)?]);
        }
        if let Some(fact) = shipping(s, ctx) {
            return Some(vec![fact]);
        }
        if s == "show all" || s == "show all items" {
            lens.only_items.clear();
            lens.exclude.clear();
        } else {
            let query = s.strip_prefix("show only ")?;
            lens.only_items = vec![only(&ctx.items, query)?.clone()];
        }
        return Some(vec![Command::QuoteLens { lens }]);
    }
    if let Some(mut lens) = ctx.todo_lens.clone() {
        if view {
            return Some(vec![by_owner(s, lens)?]);
        }
        if s == "show all" || s == "show all tasks" {
            lens.only_owners.clear();
        } else {
            let query = cut(
                s,
                &["show only ", "show tasks for ", "only show tasks for "],
            )?;
            lens.only_owners = vec![only(&ctx.owners, query)?.clone()];
        }
        return Some(vec![Command::TodoLens { lens }]);
    }
    None
}
