//! 交付物：带活公式与来源页的 .xlsx，带来源标记的 .docx。

use crate::quote_table::{compute, item_names};
use crate::zip::store;
use crate::{
    Language, Material, Money, QuoteFacts, QuoteLens, QuoteTable, SortKey, SourceRef, TodoFacts,
    TodoLens, TodoList, project_quotes, project_todos,
};

fn esc(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            // XML 1.0 does not allow these even as character references.
            '\u{fffe}' | '\u{ffff}' => {}
            '\t' | ' '.. => out.push(c),
            _ => {}
        }
    }
    out
}

fn col(mut i: usize) -> String {
    let mut s = String::new();
    loop {
        let r = u8::try_from(i % 26).unwrap_or(0);
        s.insert(0, char::from(b'A' + r));
        if i < 26 {
            return s;
        }
        i = i / 26 - 1;
    }
}

const HEAD: usize = 1;
const NUM: usize = 2;
const PENDING: usize = 3;
const PCT: usize = 4;

struct Sheet {
    rows: Vec<String>,
}

impl Sheet {
    fn text(r: usize, c: usize, s: &str, style: usize) -> String {
        format!(
            r#"<c r="{}{r}" s="{style}" t="inlineStr"><is><t xml:space="preserve">{}</t></is></c>"#,
            col(c),
            esc(s)
        )
    }
    fn num(
        lang: Language,
        r: usize,
        c: usize,
        v: Option<Money>,
        formula: Option<&str>,
        style: usize,
    ) -> String {
        match v {
            None => Self::text(r, c, lang.pending(), PENDING),
            Some(m) => {
                let f = formula
                    .filter(|f| f.len() <= 8192)
                    .map_or(String::new(), |f| format!("<f>{}</f>", esc(f)));
                format!(
                    r#"<c r="{}{r}" s="{style}">{f}<v>{}</v></c>"#,
                    col(c),
                    m.plain()
                )
            }
        }
    }
    fn push(&mut self, r: usize, cells: &[String]) {
        self.rows
            .push(format!(r#"<row r="{r}">{}</row>"#, cells.concat()));
    }
    fn xml(&self, widths: &[u32]) -> String {
        let cols: String = widths
            .iter()
            .enumerate()
            .map(|(i, w)| {
                format!(
                    r#"<col min="{0}" max="{0}" width="{w}" customWidth="1"/>"#,
                    i + 1
                )
            })
            .collect();
        format!(
            r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><cols>{cols}</cols><sheetData>{}</sheetData></worksheet>"#,
            self.rows.concat()
        )
    }
}

fn place(materials: &[Material], r: &SourceRef, lang: Language) -> String {
    r.file.and_then(|f| materials.get(f)).map_or_else(
        || lang.pick("你补充", "Provided by you").to_owned(),
        |m| {
            if lang == Language::En {
                format!("{} · line {}", m.name, r.line + 1)
            } else {
                format!("{} 第 {} 行", m.name, r.line + 1)
            }
        },
    )
}

/// 报价核对表。数字列保留公式，打开后仍可继续改；缺失项写「待确认」，不写零。
pub fn quotes_xlsx(materials: &[Material], facts: &QuoteFacts, lens: &QuoteLens) -> Vec<u8> {
    let table = project_quotes(facts, lens);
    render_quotes(materials, facts, &table, Language::Zh)
}

/// Render exactly the view being presented. Its ranks, missing cells and
/// locale are already resolved. Never re-run ranking in the export path.
pub fn render_quotes(
    materials: &[Material],
    facts: &QuoteFacts,
    table: &QuoteTable,
    lang: Language,
) -> Vec<u8> {
    let items = item_names(facts, &table.lens);
    let mut s = Sheet { rows: vec![] };
    let mut heads = vec![
        lang.pick("名次", "Rank").to_owned(),
        lang.pick("供应商", "Supplier").to_owned(),
    ];
    for (n, u) in &items {
        let unit = if u.is_empty() {
            String::new()
        } else if lang == Language::En {
            format!(" ({u})")
        } else {
            format!("（{u}）")
        };
        if lang == Language::En {
            heads.push(format!("{n} quantity{unit}"));
            heads.push(format!("{n} unit price (excl. tax)"));
        } else {
            heads.push(format!("{n} 数量{unit}"));
            heads.push(format!("{n} 单价（不含税）"));
        }
    }
    let totals = match lang {
        Language::Zh => ["货款", "税率", "税额", "运费", "含税到手价", "币种"],
        Language::En => [
            "Subtotal",
            "Tax rate",
            "Tax",
            "Shipping",
            "Delivered total",
            "Currency",
        ],
    };
    heads.extend(totals.map(str::to_owned));
    let cells: Vec<String> = heads
        .iter()
        .enumerate()
        .map(|(c, h)| Sheet::text(1, c, h, HEAD))
        .collect();
    s.push(1, &cells);
    let base = 2 + items.len() * 2;
    let mut log = Sheet { rows: vec![] };
    let log_heads = if lang == Language::En {
        ["Supplier", "Field", "Value", "Source", "Original text"]
    } else {
        ["供应商", "项目", "数值", "出处", "原文"]
    };
    log.push(
        1,
        &log_heads
            .iter()
            .enumerate()
            .map(|(c, h)| Sheet::text(1, c, h, HEAD))
            .collect::<Vec<_>>(),
    );
    let mut lr = 2;
    for (i, row) in table.rows.iter().enumerate() {
        let r = i + 2;
        let Some(q) = facts.quotes.iter().find(|q| q.id == row.id) else {
            continue;
        };
        let c = compute(q, &items);
        let rank = row
            .rank
            .map_or(lang.pending().to_owned(), |n| n.to_string());
        let mut out = vec![
            Sheet::text(r, 0, &rank, if row.rank.is_some() { 0 } else { PENDING }),
            Sheet::text(r, 1, &row.supplier, 0),
        ];
        let mut terms = Vec::new();
        let mut taxes = Vec::new();
        for (k, l) in c.items.iter().copied().enumerate() {
            let (qc, pc) = (2 + k * 2, 3 + k * 2);
            let q_cell = format!("{}{r}", col(qc));
            let p_cell = format!("{}{r}", col(pc));
            let gross = l.and_then(|l| l.gross);
            let rate = l.and_then(|l| l.tax_rate);
            out.push(Sheet::num(lang, r, qc, l.and_then(|l| l.qty), None, 0));
            if let Some((gross, rate)) = gross.zip(rate)
                && let Some(cache) = gross.net_unit_decimal(rate)
            {
                out.push(format!(
                    r#"<c r="{p_cell}" s="{NUM}"><f>{}/(1+{})</f><v>{cache}</v></c>"#,
                    gross.plain(),
                    rate.plain()
                ));
            } else {
                out.push(Sheet::num(lang, r, pc, l.and_then(|l| l.price), None, NUM));
            }
            let term = format!("ROUND({q_cell}*{p_cell},2)");
            if let Some((_, rate)) = gross.zip(rate) {
                taxes.push(format!(
                    "(ROUND({q_cell}*{p_cell}*(1+{}),2)-{term})",
                    rate.plain()
                ));
            } else if let Some(rate) = rate {
                taxes.push(format!("ROUND({term}*{},2)", rate.plain()));
            }
            terms.push(term);
        }
        let g = format!("ROUND({},2)", terms.join("+"));
        out.push(Sheet::num(lang, r, base, c.goods, Some(&g), NUM));
        let tf = if let Some(rate) = c.uniform_tax {
            out.push(Sheet::num(lang, r, base + 1, Some(rate), None, PCT));
            format!("ROUND({0}{r}*{1}{r},2)", col(base), col(base + 1))
        } else {
            let label = if c.tax.is_none() {
                lang.pending()
            } else {
                lang.pick("按品项", "Per item")
            };
            out.push(Sheet::text(r, base + 1, label, 0));
            format!("ROUND({},2)", taxes.join("+"))
        };
        out.push(Sheet::num(lang, r, base + 2, c.tax, Some(&tf), NUM));
        out.push(Sheet::num(lang, r, base + 3, q.shipping, None, NUM));
        let lf = format!(
            "{0}{r}+{1}{r}+{2}{r}",
            col(base),
            col(base + 2),
            col(base + 3)
        );
        out.push(Sheet::num(lang, r, base + 4, c.landed, Some(&lf), NUM));
        out.push(Sheet::text(
            r,
            base + 5,
            q.currency.as_deref().unwrap_or("—"),
            0,
        ));
        s.push(r, &out);
        for l in &c.lines {
            let v = l.price.map_or(lang.pending().into(), Money::display);
            let line = [
                &row.supplier,
                &format!("{} {}", l.item, lang.pick("单价", "unit price")),
                &v,
                &place(materials, &l.source, lang),
                &l.source.excerpt,
            ];
            log.push(
                lr,
                &line
                    .iter()
                    .enumerate()
                    .map(|(c, t)| Sheet::text(lr, c, t, 0))
                    .collect::<Vec<_>>(),
            );
            lr += 1;
        }
        let v = q.shipping.map_or(lang.pending().into(), Money::display);
        let (at, ex) = q.shipping_source.as_ref().map_or(
            (
                lang.pick("原文没有提到", "Unspecified").to_owned(),
                String::new(),
            ),
            |r| (place(materials, r, lang), r.excerpt.clone()),
        );
        let line = [
            row.supplier.clone(),
            lang.pick("运费", "Shipping").into(),
            v,
            at,
            ex,
        ];
        log.push(
            lr,
            &line
                .iter()
                .enumerate()
                .map(|(c, t)| Sheet::text(lr, c, t, 0))
                .collect::<Vec<_>>(),
        );
        lr += 1;
    }
    let basis = match table.lens.sort {
        SortKey::UnitPrice => lang.pick("第一项单价", "Unit price of the first item"),
        SortKey::Goods => lang.pick("货款", "Subtotal"),
        SortKey::Landed => lang.pick("含税到手价", "Delivered total"),
        SortKey::Shipping => lang.pick("运费", "Shipping"),
    };
    let direction = if table.lens.descending {
        lang.pick("从高到低", "Descending")
    } else {
        lang.pick("从低到高", "Ascending")
    };
    log.push(
        lr,
        &[
            Sheet::text(lr, 0, lang.pick("排序依据", "Ranking"), HEAD),
            Sheet::text(lr, 1, basis, 0),
            Sheet::text(lr, 2, direction, 0),
            Sheet::text(
                lr,
                4,
                lang.pick(
                    "名次以导出时的数值为准。修改单元格后请重新排序。",
                    "Ranks reflect the exported values. Re-sort after changing a cell.",
                ),
                0,
            ),
        ],
    );
    lr += 1;
    for note in &table.notes {
        log.push(
            lr,
            &[
                Sheet::text(lr, 0, lang.pick("备注", "Note"), PENDING),
                Sheet::text(lr, 4, note, 0),
            ],
        );
        lr += 1;
    }
    let mut widths = vec![12, 27];
    for head in &heads[2..base] {
        let width: usize = head.chars().map(|c| if c.is_ascii() { 1 } else { 2 }).sum();
        widths.push((width + 4).clamp(18, 58) as u32);
    }
    widths.extend([16, 15, 15, 15, 20, 12]);
    let title = lang.pick("报价核对", "Quotes");
    let sources = lang.pick("来源", "Sources");
    store(&[
        ("[Content_Types].xml", r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>"#.into()),
        ("_rels/.rels", rels("xl/workbook.xml")),
        ("xl/workbook.xml", format!(r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="{title}" sheetId="1" r:id="rId1"/><sheet name="{sources}" sheetId="2" r:id="rId2"/></sheets></workbook>"#)),
        ("xl/_rels/workbook.xml.rels", r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>"#.into()),
        ("xl/styles.xml", r##"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="2"><numFmt numFmtId="164" formatCode="#,##0.00##"/><numFmt numFmtId="165" formatCode="0.00%"/></numFmts><fonts count="3"><font><sz val="12"/><name val="PingFang SC"/></font><font><b/><sz val="12"/><name val="PingFang SC"/></font><font><sz val="12"/><color rgb="FF9D0D08"/><name val="PingFang SC"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="5"><xf xfId="0"/><xf fontId="1" applyFont="1" xfId="0"/><xf numFmtId="164" applyNumberFormat="1" xfId="0"/><xf fontId="2" applyFont="1" xfId="0"/><xf numFmtId="165" applyNumberFormat="1" xfId="0"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>"##.into()),
        ("xl/worksheets/sheet1.xml", s.xml(&widths)),
        ("xl/worksheets/sheet2.xml", log.xml(&[26, 20, 12, 30, 70])),
    ])
}

fn rels(target: &str) -> String {
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="{target}"/></Relationships>"#
    )
}

fn para(runs: &[(&str, u32, bool, &str)], before: u32) -> String {
    let body: String = runs
        .iter()
        .map(|(t, size, bold, color)| {
            let b = if *bold { "<w:b/>" } else { "" };
            format!(
                r#"<w:r><w:rPr><w:rFonts w:ascii="PingFang SC" w:eastAsia="PingFang SC" w:hAnsi="PingFang SC"/>{b}<w:color w:val="{color}"/><w:sz w:val="{size}"/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r>"#,
                esc(t)
            )
        })
        .collect();
    format!(
        r#"<w:p><w:pPr><w:spacing w:before="{before}" w:after="60" w:line="320" w:lineRule="auto"/></w:pPr>{body}</w:p>"#
    )
}

/// 会议待办汇总。每条都带来源标记。
pub fn todos_docx(materials: &[Material], facts: &TodoFacts, lens: &TodoLens) -> Vec<u8> {
    let list = project_todos(facts, lens);
    render_todos(materials, &list, Language::Zh)
}

pub fn render_todos(materials: &[Material], list: &TodoList, lang: Language) -> Vec<u8> {
    let mut body = para(
        &[(
            lang.pick("会议待办汇总", "Meeting tasks"),
            40,
            true,
            "0C0C0C",
        )],
        0,
    );
    body.push_str(&para(&[(&list.headline, 24, false, "555555")], 0));
    for g in &list.groups {
        let d = if g.detail.is_empty() {
            String::new()
        } else {
            format!("  {}", g.detail)
        };
        body.push_str(&para(
            &[(&g.title, 28, true, "0C0C0C"), (&d, 22, false, "777777")],
            320,
        ));
        for t in &g.items {
            let who = t
                .owner
                .as_deref()
                .unwrap_or(lang.pick("负责人待确认", "Unassigned"));
            let due = t
                .due
                .as_deref()
                .unwrap_or(lang.pick("截止日期待确认", "No due date"));
            let meta = format!(
                "{who} · {due} · {}{}",
                lang.pick("来源：", "Source · "),
                place(materials, &t.source, lang)
            );
            body.push_str(&para(
                &[("☐ ", 24, false, "0C0C0C"), (&t.text, 24, false, "0C0C0C")],
                120,
            ));
            body.push_str(&para(&[(&meta, 19, false, "777777")], 0));
        }
    }
    for n in &list.notes {
        body.push_str(&para(&[(n, 19, false, "9D0D08")], 200));
    }
    store(&[
        ("[Content_Types].xml", r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>"#.into()),
        ("_rels/.rels", rels("word/document.xml")),
        ("word/document.xml", format!(r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>{body}<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr></w:body></w:document>"#)),
    ])
}
