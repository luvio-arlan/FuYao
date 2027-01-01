//! These are independent of the app locale and use only synthetic documents.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use fuyaevidence::*;

fn note(text: &str) -> Material {
    Material {
        name: "Standup.md".into(),
        text: text.into(),
    }
}

#[test]
fn skip_completed_checkboxes_and_preserve_literal_owner_in_task_text() {
    let notes = [note(
        "## 业务\n- [x] 行动项：已完成。\n- [X] 待办：已提交。\n- 待办：确定负责人和截止时间。负责人：林舟。截止：2月29日。\n- 行动项：核实日期。截止：2月31日。",
    )];
    let list = project_todos(&read_todos(&notes), &TodoLens::default());
    assert_eq!(list.total, 2);
    assert_eq!(list.groups[0].items[0].text, "确定负责人和截止时间");
    assert_eq!(list.groups[0].items[0].owner.as_deref(), Some("林舟"));
    assert_eq!(list.groups[0].items[0].due.as_deref(), Some("2 月 29 日"));
    assert_eq!(list.groups[0].items[1].due, None);
}

#[test]
fn agenda_headers_do_not_mix_decisions_risks_or_finished_items_with_work() {
    let notes = [note(
        "## Winter planning\nDate: 2026-12-27\n### Action items\n- Draft the outline | Owner: June Wu | Due: Jan 4, 2027\n- [x] Send old slides\n- Decision: Review again\n- Risk: Delay\n### Decisions\n- Replace the template\n- [ ] Meet the designers. Assignee: Sam. Due: 2026-12-31\n- ACTION ITEM: Find a new owner. Owner: TBC. Due: 02/03/27\nTODO: Recheck the date. Due: 2027-02-29",
    )];
    let facts = read_todos(&notes);
    assert_eq!(facts.todos.len(), 4);
    assert_eq!((facts.skipped_decisions, facts.skipped_risks), (1, 1));
    let list = project_todos(
        &facts,
        &TodoLens {
            group: GroupBy::Due,
            ..Default::default()
        },
    );
    let all: Vec<_> = list.groups.iter().flat_map(|g| &g.items).collect();
    assert_eq!(all[0].owner.as_deref(), Some("Sam"));
    assert_eq!(all[0].due.as_deref(), Some("2026 年 12 月 31 日"));
    assert_eq!(all[1].owner.as_deref(), Some("June Wu"));
    assert_eq!(all[1].text, "Draft the outline");
    assert_eq!(all[1].source.line, 3);
    assert_eq!(all[1].meeting, "Winter planning");
    assert_eq!(all[1].due.as_deref(), Some("2027 年 1 月 4 日"));
    assert_eq!(all[2].text, "Find a new owner");
    assert_eq!(all[2].owner, None);
    assert!(all[2].due.is_none() && all[3].due.is_none());
}

fn landed() -> QuoteLens {
    QuoteLens {
        sort: SortKey::Landed,
        ..Default::default()
    }
}

#[test]
fn a_missing_item_or_quantity_can_never_win_by_being_summed_as_zero() {
    let materials = [
        note("供应商：松林\n品名  数量  不含税单价  税率\n笔  5  2  0%\n纸  1  2  0%\n运费：0元"),
        note("供应商：梅林\n品名  数量  不含税单价  税率\n纸  1  1  0%\n运费：0元"),
    ];
    let facts = read_quotes(&materials, &[]);
    for lens in [
        landed(),
        QuoteLens {
            only_items: vec!["笔".into()],
            ..landed()
        },
    ] {
        let table = project_quotes(&facts, &lens);
        assert_eq!(table.rows[0].short, "松林");
        assert_eq!(table.rows[1].rank, None);
        assert_eq!(table.pending, 1);
        assert_eq!(table.rows[1].cells.last().unwrap().text, "待确认");
    }
}

#[test]
fn on_recalculation_the_xlsx_matches_fixed_point_rounding() {
    let m = [note(
        "供应商：松林\n品名  数量  不含税单价  税率\n笔  1  0.005  0%\n纸  1  0.005  0%\n运费：0元",
    )];
    let bytes = quotes_xlsx(&m, &read_quotes(&m, &[]), &landed());
    let book = String::from_utf8_lossy(&bytes);
    assert!(
        book.contains("ROUND(C2*D2,2)+ROUND(E2*F2,2)"),
        "round each line before summing"
    );
    assert!(book.contains("<v>0.02</v>"));
}

#[test]
fn malformed_currency_is_not_silently_multiplied() {
    for invalid in ["12,50", "1,23,4", "1,000,00", "1.00,00", "1,0.90"] {
        assert!(Money::parse(invalid).is_none(), "{invalid}");
    }
    for invalid in [
        "-12.00",
        "1–20",
        "约 30",
        "低至 9.9",
        "1e6",
        "1,2",
        "USD 5 or 2",
    ] {
        let m = note(&format!(
            "供应商：松林\n品名  数量  不含税单价  税率\n纸  1  {invalid}  10%\n运费：0元"
        ));
        assert!(
            project_quotes(&read_quotes(&[m], &[]), &landed())
                .rows
                .iter()
                .all(|r| r.rank.is_none()),
            "{invalid}"
        );
    }
}

fn quote(name: &str, price: &str, shipping: &str) -> Material {
    note(&format!(
        "Supplier: {name}\nItem,Qty,Unit Price (excl. tax),Tax rate\n\"Pens, black\",2 boxes,\"{price}\",10%\nShipping: {shipping}"
    ))
}

#[test]
fn mixed_currencies_and_missing_tax_bases_do_not_produce_fake_rankings() {
    let facts = read_quotes(
        &[
            quote("Atlas", "USD 1,125.00", "free"),
            quote("Bay", "EUR 50", "EUR 2"),
        ],
        &[],
    );
    let table = project_quotes(&facts, &landed());
    assert_eq!(table.rows.len(), 2);
    assert!(table.rows.iter().all(|r| r.rank.is_none()));
    assert_eq!(table.rows[0].cells.last().unwrap().text, "2,475.00");
    assert_eq!(table.rows[1].cells.last().unwrap().text, "112.00");
    assert!(!table.headline.contains("最低"));
    assert!(table.notes.iter().any(|n| n.contains("币种")));
    let mut other = quote("No tax basis", "$2", "free");
    other.text = other.text.replace(" (excl. tax)", "");
    assert_eq!(
        project_quotes(&read_quotes(&[other], &[]), &landed()).rows[0].rank,
        None
    );
}

#[test]
fn unknowns_in_a_second_item_cannot_be_dropped_to_make_a_supplier_cheaper() {
    for bad in [
        "TBD",
        "1–20",
        "",
        "0.1 per unit over 500",
        "-4",
        "approx. $5",
    ] {
        let m = note(&format!(
            "Vendor: North\n| Item | Quantity | Price before tax | VAT |\n|---|---|---|---|\n|Mouse|2|10|5%|\n|Board|4|{bad}|5%|\nDelivery: included"
        ));
        let t = project_quotes(&read_quotes(&[m], &[]), &landed());
        assert_eq!(t.rows.len(), 1);
        assert_eq!(t.rows[0].rank, None, "{bad}");
    }
}

#[test]
fn shipping_must_be_a_fixed_amount_for_the_whole_order() {
    for shipping in [
        "free over $50",
        "from USD 20",
        "included (over $100)",
        "$30 per item",
        "USD 5–10",
        "$12 plus tax",
        "TBD",
        "EUR 3",
    ] {
        let m = quote("Bay", "USD 10", shipping);
        let t = project_quotes(&read_quotes(&[m], &[]), &landed());
        assert_eq!(t.rows[0].rank, None, "{shipping}");
    }
}

#[test]
fn different_order_sizes_and_duplicate_line_items_are_not_equivalent() {
    let a = quote("Cove", "USD 8", "Free");
    for sub in ["1 box", "1 boxes", "2 crates"] {
        let mut b = quote("Dale", "USD 6", "free");
        b.text = b.text.replace("2 boxes", sub);
        let t = project_quotes(&read_quotes(&[a.clone(), b], &[]), &landed());
        assert!(t.rows.iter().all(|r| r.rank.is_none()), "{sub}");
    }
    let d = note(
        "Supplier: Delta\nItem,Qty,Unit price excl tax,Tax\nPen,2,10,5%\nPen,3,7,5%\nShipping: free",
    );
    let t = project_quotes(&read_quotes(&[d], &[]), &landed());
    assert!(t.rows[0].rank.is_none());
    assert!(!t.notes.is_empty());
}

#[test]
fn a_price_is_not_a_winner_until_there_is_a_comparison() {
    let sources = ["12", "TBD"]
        .iter()
        .enumerate()
        .map(|(i, s)| Material {
            name: format!("Studio{i}.txt"),
            text: format!("Item,Qty,Unit price excl tax,Tax\nPaint,4,USD 5,5%\nShipping: {s}"),
        })
        .collect::<Vec<_>>();
    let lens = QuoteLens {
        sort: SortKey::Landed,
        ..Default::default()
    };
    for language in [Language::Zh, Language::En] {
        let table = project_quotes_in(&read_quotes(&sources, &[]), &lens, language);
        assert_eq!(table.pending, 1);
        assert!(!table.headline.contains("最低") && !table.headline.contains("Lowest"));
        assert!(table.headline.contains("33.00"));
        assert!(table.detail.contains("Studio1"));
    }
}

#[test]
fn a_tie_for_one_item_is_not_a_tie_for_the_basket() {
    let sources = ["2","5"].iter().enumerate().map(|(i,s)| Material{
        name:format!("Studio{i}.txt"),
        text:format!("Item,Qty,Unit price excl tax,Tax\nPaint,4,USD 5,5%\nBrushes,3,USD {s},5%\nShipping: 1"),
    }).collect::<Vec<_>>();
    let table = project_quotes_in(
        &read_quotes(&sources, &[]),
        &QuoteLens::default(),
        Language::En,
    );
    assert!(table.headline.contains("Paint"));
    assert!(table.detail.contains("first item"));
}
