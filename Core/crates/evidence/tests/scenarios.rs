//! 用 FuYao Bench 的真实素材验收场景二、三的成功判据。
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use fuyaevidence::*;

fn load(scene: &str, names: &[&str]) -> Vec<Material> {
    let base = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../fixtures/scenarios");
    names
        .iter()
        .map(|n| Material {
            name: (*n).to_owned(),
            text: std::fs::read_to_string(format!("{base}/{scene}/material/{n}")).unwrap(),
        })
        .collect()
}

fn quotes() -> Vec<Material> {
    load(
        "scene3_quote_compare",
        &[
            "quote_a_chenguang.txt",
            "quote_b_yuanda.txt",
            "quote_c_qinghe.txt",
        ],
    )
}

fn get<'a>(t: &'a QuoteTable, who: &str, key: &str) -> &'a str {
    let r = t.rows.iter().find(|r| r.supplier.contains(who)).unwrap();
    &r.cells.iter().find(|c| c.key == key).unwrap().text
}

fn order(t: &QuoteTable) -> Vec<(&str, Option<usize>)> {
    t.rows.iter().map(|r| (r.short.as_str(), r.rank)).collect()
}

fn landed() -> QuoteLens {
    QuoteLens {
        sort: SortKey::Landed,
        ..Default::default()
    }
}

#[test]
fn scene3_first_pass_by_unit_price() {
    let t = project_quotes(&read_quotes(&quotes(), &[]), &QuoteLens::default());
    assert_eq!(
        order(&t),
        [
            ("青禾纸业", Some(1)),
            ("远达文具", Some(2)),
            ("晨光办公用品", Some(3))
        ]
    );
    assert_eq!(t.headline, "青禾纸业单价最低");
}

#[test]
fn scene3_steer_to_landed_matches_fixture() {
    let t = project_quotes(&read_quotes(&quotes(), &[]), &landed());
    assert_eq!(
        order(&t),
        [
            ("远达文具", Some(1)),
            ("晨光办公用品", Some(2)),
            ("青禾纸业", None)
        ]
    );
    // 期望值只有一份：Bench 夹具。
    let base = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../fixtures/scenarios/scene3_quote_compare"
    );
    let fixture: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(format!("{base}/initial_window_snapshot.json")).unwrap(),
    )
    .unwrap();
    for (who, want) in fixture["expected_table"]["rows"].as_object().unwrap() {
        for (key, field) in [
            ("goods", "goods_before_tax"),
            ("tax", "tax"),
            ("shipping", "shipping"),
            ("landed", "landed_total"),
        ] {
            let got = get(&t, who, key).replace(',', "");
            match want[field].as_f64() {
                Some(v) => assert_eq!(got, format!("{v:.2}"), "{who}.{key}"),
                None => assert_eq!(got, "待确认", "{who}.{key}"),
            }
        }
    }
    assert_eq!(t.headline, "远达文具到手价最低，5,448.40 元");
    assert!(t.detail.contains("青禾纸业没写运费"));
}

#[test]
fn every_value_points_back_to_its_source_line() {
    let ms = quotes();
    let t = project_quotes(&read_quotes(&ms, &[]), &landed());
    for c in t.rows.iter().flat_map(|r| &r.cells) {
        assert!(!c.refs.is_empty(), "{} has no source", c.key);
        for r in &c.refs {
            let line = ms[r.file.unwrap()].text.lines().nth(r.line).unwrap();
            assert_eq!(line.trim(), r.excerpt);
        }
    }
}

#[test]
fn steering_keeps_every_checked_value() {
    let f = read_quotes(&quotes(), &[]);
    let (a, b) = (
        project_quotes(&f, &QuoteLens::default()),
        project_quotes(&f, &landed()),
    );
    for ra in &a.rows {
        let rb = b.rows.iter().find(|r| r.id == ra.id).unwrap();
        let v = |r: &QuoteRow| r.cells.iter().map(|c| c.text.clone()).collect::<Vec<_>>();
        assert_eq!(v(ra), v(rb));
    }
}

#[test]
fn user_can_fill_the_missing_shipping() {
    let u = [UserFact {
        subject: "青禾".into(),
        value: "20".into(),
    }];
    let t = project_quotes(&read_quotes(&quotes(), &u), &landed());
    assert_eq!(get(&t, "青禾", "landed"), "5,755.88");
    assert_eq!(order(&t)[1], ("青禾纸业", Some(2)));
    assert_eq!(t.pending, 0);
}

#[test]
fn ambiguous_short_name_changes_nothing() {
    let u = [UserFact {
        subject: "文具".into(),
        value: "20".into(),
    }];
    let mut ms = quotes();
    ms[2].text = ms[2].text.replace("青禾纸业", "青禾文具");
    let t = project_quotes(&read_quotes(&ms, &u), &landed());
    assert_eq!(get(&t, "青禾", "shipping"), "待确认");
    assert_eq!(get(&t, "远达", "shipping"), "0.00");
}

fn one(shipping: &str, head: &str) -> QuoteTable {
    let text =
        format!("供应商：甲乙\n\n品名  数量  {head}  税率\n纸  10 包  113.00  13%\n\n{shipping}\n");
    project_quotes(
        &read_quotes(
            &[Material {
                name: "x.txt".into(),
                text,
            }],
            &[],
        ),
        &landed(),
    )
}

#[test]
fn conditional_shipping_is_never_guessed() {
    for s in [
        "运费：满 500 元包邮",
        "运费：另计",
        "运费：12 元/件",
        "运费：约 30 元",
        "运费：到付",
        "运费：待定",
        "",
        "备注：量大从优",
    ] {
        assert_eq!(
            get(&one(s, "单价（不含税）"), "甲乙", "shipping"),
            "待确认",
            "{s}"
        );
    }
    for (s, v) in [
        ("运费：包邮", "0.00"),
        ("运费: 1,200.5 元", "1,200.50"),
        ("运费：0 元", "0.00"),
    ] {
        assert_eq!(get(&one(s, "单价（不含税）"), "甲乙", "shipping"), v, "{s}");
    }
}

#[test]
fn tax_basis_is_respected_or_flagged() {
    assert_eq!(
        get(&one("运费：0 元", "单价（不含税）"), "甲乙", "landed"),
        "1,276.90"
    );
    assert_eq!(
        get(&one("运费：0 元", "单价（含税）"), "甲乙", "landed"),
        "1,130.00"
    );
    let t = one("运费：0 元", "单价");
    assert_eq!(get(&t, "甲乙", "landed"), "待确认");
    assert!(t.notes[0].contains("没写单价是否含税"));
}

#[test]
fn unrelated_file_is_reported_not_swallowed() {
    let mut ms = quotes();
    ms.push(Material {
        name: "午饭.txt".into(),
        text: "今天吃面".into(),
    });
    let t = project_quotes(&read_quotes(&ms, &[]), &landed());
    assert_eq!(t.rows.len(), 3);
    assert!(t.notes.iter().any(|n| n.contains("午饭.txt")));
}

fn notes() -> Vec<Material> {
    load(
        "scene2_meeting_todos",
        &[
            "meeting_notes_0304.md",
            "meeting_notes_0305.md",
            "meeting_notes_0306.md",
        ],
    )
}

#[test]
fn scene2_collects_action_items_only() {
    let ms = notes();
    let f = read_todos(&ms);
    let expected = ms
        .iter()
        .flat_map(|m| m.text.lines())
        .filter(|l| l.starts_with("- 行动项："))
        .count();
    let l = project_todos(&f, &TodoLens::default());
    assert_eq!((l.total, expected), (14, 14));
    assert_eq!(l.groups.len(), 7);
    assert!(
        l.groups
            .iter()
            .flat_map(|g| &g.items)
            .all(|t| t.owner.is_some() && t.due.is_some())
    );
    for t in l.groups.iter().flat_map(|g| &g.items) {
        let line = ms[t.source.file.unwrap()]
            .text
            .lines()
            .nth(t.source.line)
            .unwrap();
        assert!(line.contains(&t.text));
    }
}

#[test]
fn scene2_lens_regroups_without_losing_items() {
    let f = read_todos(&notes());
    let ids = |g| {
        let l = project_todos(
            &f,
            &TodoLens {
                group: g,
                ..Default::default()
            },
        );
        let mut v: Vec<usize> = l
            .groups
            .iter()
            .flat_map(|g| g.items.iter().map(|t| t.id))
            .collect();
        v.sort_unstable();
        v
    };
    assert_eq!(ids(GroupBy::Meeting), ids(GroupBy::Owner));
    assert_eq!(ids(GroupBy::Meeting), ids(GroupBy::Due));
    let l = project_todos(
        &f,
        &TodoLens {
            only_owners: vec!["周启".into()],
            ..Default::default()
        },
    );
    assert!(l.headline.starts_with("周启有"));
}

#[test]
fn exports_are_deterministic_and_carry_sources() {
    let (ms, f) = (quotes(), read_quotes(&quotes(), &[]));
    let x = quotes_xlsx(&ms, &f, &landed());
    assert_eq!(x, quotes_xlsx(&ms, &f, &landed()));
    let s = String::from_utf8_lossy(&x);
    assert!(s.contains("待确认") && s.contains("quote_c_qinghe.txt 第") && s.contains("<f>"));
    let d = todos_docx(&notes(), &read_todos(&notes()), &TodoLens::default());
    assert_eq!(
        String::from_utf8_lossy(&d)
            .matches("来源：meeting_notes_")
            .count(),
        14
    );
    if let Ok(dir) = std::env::var("FUYA_EXPORT_DIR") {
        std::fs::write(format!("{dir}/报价核对.xlsx"), x).unwrap();
        std::fs::write(format!("{dir}/会议待办汇总.docx"), d).unwrap();
    }
}

#[test]
fn visible_excel_rows_keep_gaps_and_do_not_turn_a_formula_into_free_shipping() {
    let materials = ["12", "[formula]"].iter().enumerate().map(|(n, shipping)| Material {
        name: format!("Sheet{n}.xlsx · Offer"),
        text: format!("Supplier\tStudio{n}\nCurrency\tUSD\n\nItem\tQty\tUnit price excl tax\tTax\nNotebooks\t20\t4\t5%\n\nPens\t10\t2\t10%\n\nShipping\t{shipping}"),
    }).collect::<Vec<_>>();
    let facts = read_quotes(&materials, &[]);
    assert_eq!(facts.quotes.len(), 2);
    assert_eq!(facts.quotes[0].lines.len(), 2);
    assert_eq!(facts.quotes[0].lines[1].source.line, 6);
    assert_eq!(facts.quotes[0].supplier, "Studio0");
    let view = project_quotes(&facts, &landed());
    assert_eq!(get(&view, "Studio0", "landed"), "118.00");
    assert_eq!(view.pending, 1);
    assert_eq!(view.rows[1].rank, None);
    assert!(facts.quotes[1].shipping.is_none());
}
