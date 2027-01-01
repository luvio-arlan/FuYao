#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
use fuyasheet::{Error, Output, Request, run};
use serde_json::{Value, json};
use std::io::{Cursor, Read, Write};
use zip::{ZipArchive, ZipWriter, write::SimpleFileOptions};

const TAB: &str = r#"<worksheet><dimension ref="A1:E5"/><sheetData>
<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>Name</t></is></c><c r="C1" t="inlineStr"><is><t>Score</t></is></c></row>
<row r="2"><c r="A2" t="inlineStr"><is><t>0001</t></is></c><c r="B2" s="4"/><c r="C2"><f>5+6</f><v>11</v></c></row>
<row r="4"><c r="A4"><v>2</v></c><c r="B4"><v>11</v></c></row>
<row r="5" hidden="1"><c r="A5"><v>9999</v></c></row>
</sheetData><mergeCells count="1"><mergeCell ref="D2:E2"/></mergeCells></worksheet>"#;
const PATH: &str = "xl/worksheets/sheet42.xml";

fn book(sheet: &str) -> Vec<u8> {
    custom(sheet, None)
}

fn custom(sheet: &str, extra: Option<(&str, &str)>) -> Vec<u8> {
    let mut w = ZipWriter::new(Cursor::new(Vec::new()));
    let parts = [
        ("[Content_Types].xml", "<Types/>"),
        (
            "xl/workbook.xml",
            r#"<workbook xmlns:r="https://example.invalid"><sheets><sheet r:id="a" name="Form"/><sheet state="veryHidden" r:id="b" name="private"/></sheets></workbook>"#,
        ),
        (
            "xl/_rels/workbook.xml.rels",
            r#"<Relationships><Relationship Id="a" Type="/worksheet" Target="/xl/worksheets/sheet42.xml"/><Relationship Id="b" Type="/worksheet" Target="worksheets/sheet2.xml"/><Relationship Id="c" Type="/sharedStrings" Target="sharedStrings.xml"/></Relationships>"#,
        ),
        (PATH, sheet),
        ("xl/worksheets/sheet2.xml", "<worksheet>private</worksheet>"),
        (
            "xl/sharedStrings.xml",
            r#"<sst><si><r><t>I</t></r><r><t>D</t></r><rPh><t>ignored</t></rPh></si></sst>"#,
        ),
    ];
    for (name, contents) in parts.into_iter().chain(extra) {
        w.start_file(name, SimpleFileOptions::default()).unwrap();
        w.write_all(contents.as_bytes()).unwrap();
    }
    w.finish().unwrap().into_inner()
}

fn read(bytes: &[u8], path: &str) -> String {
    let mut z = ZipArchive::new(Cursor::new(bytes)).unwrap();
    let mut out = String::new();
    z.by_name(path).unwrap().read_to_string(&mut out).unwrap();
    out
}

fn fill(sheet: &str, changes: Value) -> Result<Output, Error> {
    let req = serde_json::from_value(json!({"op":"fill","changes":changes})).unwrap();
    run(req, &book(sheet), &[])
}

fn by_id(source: &str) -> Result<Output, Error> {
    let req = serde_json::from_value(json!({"op":"match","key":"id","format":"csv"})).unwrap();
    run(req, &book(TAB), source.as_bytes())
}

#[test]
fn shared_and_inline_strings_with_hidden_rows_and_tabs_excluded() {
    let report = run(Request::Inspect, &book(TAB), &[]).unwrap().report;
    assert_eq!(report.sheets, vec!["Form"]);
    assert!(report.text.contains("A1=\"ID\""));
    assert!(report.text.contains("A2=\"0001\""));
    assert!(!report.text.contains("9999"));
    assert!(!report.text.contains("private"));
    assert!(report.text.contains("[formula]"));
}

#[test]
fn reject_overwrites_merges_hidden_cells_and_bad_coordinates_atomically() {
    for (addr, expected) in [
        ("C2", Error::Occupied),
        ("b4", Error::Occupied),
        ("D2", Error::Merged),
        ("E2", Error::Merged),
        ("B5", Error::Hidden),
        ("XFE1", Error::Address),
        ("XFD1048577", Error::Address),
        ("A0", Error::Address),
        ("A01", Error::Address),
        ("A-1", Error::Address),
        ("A007", Error::Address),
        ("M2:B3", Error::Address),
    ] {
        let r = fill(
            TAB,
            json!([{"cell":"B2","value":"first"},{"cell":addr,"value":1}]),
        );
        assert_eq!(r.unwrap_err(), expected, "{addr}");
    }
    assert_eq!(
        fill(
            TAB,
            json!([{"cell":"B2","value":1},{"cell":"b2","value":"x"}])
        )
        .unwrap_err(),
        Error::Duplicate
    );
}

#[test]
fn keyed_join_preserves_ids_formulas_styles_and_unrelated_parts() {
    let result =
        by_id("\u{feff}Score,ID,Name\r\n89,2,First\r\n100,0001,\"A,B & 晓明\"\r\n7,1,Other\r\n")
            .unwrap();
    let stats = &result.report.stats;
    assert_eq!(
        (stats.matched, stats.kept, stats.missing, stats.unused),
        (2, 2, 0, 1)
    );
    assert!(stats.missing_rows.is_empty());
    assert_eq!(stats.unused_rows, [4]);
    assert_eq!(stats.preserved_cells.len(), 2);
    assert_eq!(result.report.changes.len(), 2);
    assert_eq!(result.report.changes[0].source.as_deref(), Some("C3"));
    let xml = read(&result.bytes, PATH);
    assert!(xml.contains(r#"<c r="B2" s="4" t="inlineStr">"#));
    assert!(xml.contains("A,B &amp; 晓明"));
    assert!(xml.contains("<f>5+6</f><v>11</v>"));
    assert_eq!(
        read(&result.bytes, "xl/worksheets/sheet2.xml"),
        "<worksheet>private</worksheet>"
    );
    assert!(xml.contains(r#"<c r="C4""#));
}

#[test]
fn duplicate_and_absent_identifiers_are_not_guessed() {
    assert_eq!(
        by_id("ID,Name\n0001,D\n0001,E").unwrap_err(),
        Error::Ambiguous
    );
    assert_eq!(by_id("ID,Name,NAME\n0001,D,E").unwrap_err(), Error::Header);
    assert_eq!(by_id("Code,Name\n0001,D").unwrap_err(), Error::Key);
    assert_eq!(by_id("ID,Name\n1,D").unwrap_err(), Error::NoChanges);
    let report = by_id("ID,Name\n0001,\"Ada\nLovelace\"").unwrap().report;
    assert_eq!(report.stats.missing, 1);
    assert_eq!(report.changes[0].value, "Ada\nLovelace");
}

#[test]
fn write_sparse_empty_sheet_preserves_namespace_row_order_and_range() {
    let sheet =
        r#"<s:worksheet xmlns:s="urn:test"><s:dimension ref="A1"/><s:sheetData/></s:worksheet>"#;
    let r = fill(sheet,json!([{"cell":"XFD1048576","value":true},{"cell":"b2","value":0.5},{"cell":"A1","value":" =1+2 "},{"cell":"Z2","value":"<hello>&🌱"}])).unwrap();
    let xml = read(&r.bytes, PATH);
    assert!(xml.contains(r#"<s:dimension ref="A1:XFD1048576"/>"#));
    assert!(xml.contains(r#"<s:c r="A1" t="inlineStr"><s:is><s:t xml:space="preserve"> =1+2 "#));
    assert!(xml.contains(r#"<s:c r="B2" t="n"><s:v>0.5</s:v>"#));
    assert!(xml.contains(r#"<s:c r="XFD1048576" t="b"><s:v>1</s:v>"#));
    assert!(xml.contains("&lt;hello&gt;&amp;🌱"));
    assert!(xml.len() < 1_000);
    assert_eq!(
        fill(sheet, json!([{"cell":"XFE1048576","value":true}])).unwrap_err(),
        Error::Address
    );
}

#[test]
fn insert_adjacent_to_other_edits_and_keep_empty_row_metadata_and_bom() {
    let tab = "\u{feff}<worksheet><sheetData><row r=\"2\" ht=\"24\"/><row r=\"3\"><c r=\"D3\"/><c r=\"G3\"><v>16</v></c></row></sheetData></worksheet>";
    let changes = [
        "D3", "A3", "B3", "C3", "E3", "F3", "H3", "I3", "D2", "A2", "A1", "A5", "B4",
    ]
    .into_iter()
    .map(|s| json!({"cell":s,"value":s}))
    .collect::<Vec<_>>();
    let r = fill(tab, json!(changes)).unwrap();
    let xml = read(&r.bytes, PATH);
    assert!(xml.starts_with('\u{feff}'));
    assert!(xml.contains(r#"<row r="2" ht="24"><c r="A2""#));
    assert_eq!(r.report.changes.len(), 13);
    assert_eq!(r.report.changes[0].cell, "A1");
    assert_eq!(r.report.changes[12].cell, "A5");
}

#[test]
fn control_cells_protected_sheets_and_unsupported_values_are_not_filled() {
    for (tab, err) in [
        (
            TAB.replace(
                "<sheetData>",
                "<cols><col min=\"1\" max=\"2\" hidden=\"1\"/></cols><sheetData>",
            ),
            Error::Hidden,
        ),
        (
            TAB.replace(
                "</sheetData>",
                "</sheetData><sheetProtection sheet=\"true\"/>",
            ),
            Error::Protected,
        ),
        (
            TAB.replace("<f>", "<f ref=\"B2:C2\" t=\"array\">"),
            Error::Merged,
        ),
        (TAB.replace(" s=\"4\"", " vm=\"1\""), Error::Occupied),
    ] {
        assert_eq!(
            fill(&tab, json!([{"cell":"B2","value":"Risk"}])).unwrap_err(),
            err
        );
    }
    for v in [
        json!(null),
        json!(["a"]),
        json!("a\u{0}x"),
        json!("    "),
        json!("_x000A_"),
        json!(9876543210123456_i64),
        json!("😄".repeat(16_384)),
    ] {
        assert_eq!(
            fill(TAB, json!([{"cell":"B2","value":v}])).unwrap_err(),
            Error::Value
        );
    }
    for s in [
        "=1+1",
        "+1-2",
        "-0001",
        "@name",
        "001",
        "2026-05-29",
        "Sánchez / 李",
    ] {
        let r = fill(TAB, json!([{"cell":"B2","value":s}])).unwrap();
        let content = read(&r.bytes, PATH);
        assert!(content.contains(r#"<c r="B2" s="4" t="inlineStr">"#));
        assert_eq!(r.report.changes[0].value, s);
    }
}

#[test]
fn refuses_broken_packages_and_external_automations() {
    for (name, text, err) in [
        ("xl/vbaProject.bin", "ignored", Error::Unsupported),
        (
            "xl/externalLinks/externalLink1.xml",
            "<link/>",
            Error::Unsupported,
        ),
        (
            "xl/worksheets/_rels/sheet42.xml.rels",
            r#"<Relationships><Relationship Target="https://example.invalid/1" TargetMode="External"/></Relationships>"#,
            Error::External,
        ),
        ("XL/WORKBOOK.XML", "<workbook/>", Error::Unsupported),
        ("../temp", "ignored", Error::Unsupported),
    ] {
        let bytes = custom(TAB, Some((name, text)));
        assert_eq!(run(Request::Inspect, &bytes, &[]).unwrap_err(), err);
    }
    for xml in [
        "<workbook/>",
        "<sheetData><row>",
        "<!DOCTYPE sheetData><sheetData/>",
        "<sheetData><row r=\"0\"/></sheetData>",
        "<sheetData/><sheetData/>",
        "<sheetData><row><c r=\"B1\"/><c r=\"A1\"/></row></sheetData>",
    ] {
        assert!(run(Request::Inspect, &book(xml), &[]).is_err());
    }
    let mut bytes = book(TAB);
    bytes.truncate(bytes.len() / 2);
    assert!(run(Request::Inspect, &bytes, &[]).is_err());
}

#[test]
fn batch_is_bounded_and_explicit_sheet_must_be_visible() {
    let changes = (1..=5001)
        .map(|r| json!({"cell":format!("B{r}"),"value":r}))
        .collect::<Vec<_>>();
    assert_eq!(
        fill("<worksheet><sheetData/></worksheet>", json!(changes)).unwrap_err(),
        Error::Limit
    );
    let req = serde_json::from_value(
        json!({"op":"fill","sheet":"private","changes":[{"cell":"A1","value":true}]}),
    )
    .unwrap();
    assert_eq!(run(req, &book(TAB), &[]).unwrap_err(), Error::Sheet);
    let req = serde_json::from_value(
        json!({"op":"match","sourceSheet":"Form","key":"id","format":"xlsx"}),
    )
    .unwrap();
    let src = book(&TAB.replace(
        r#"<c r="B2" s="4"/>"#,
        r#"<c r="B2" t="inlineStr"><is><t>Anne</t></is></c>"#,
    ));
    let result = run(req, &book(TAB), &src).unwrap();
    assert_eq!(result.report.changes.len(), 1);
    assert_eq!(result.report.changes[0].value, "Anne");
    assert_eq!(result.report.changes[0].source.as_deref(), Some("B2"));
}

#[test]
fn unmatched_locations_use_original_row_numbers_without_exposing_keys() {
    let report = by_id("ID,Name\n99999,unused\n0001,Ling\n77777,unused\n")
        .unwrap()
        .report;
    let stats = report.stats;
    assert_eq!(stats.missing_rows, [4]);
    assert_eq!(stats.unused_rows, [2, 4]);
    assert_eq!(stats.unused, 2);
    assert_eq!(stats.missing, 1);
    assert!(!serde_json::to_string(&stats).unwrap().contains("99999"));
}

const MULTI_FORM: &[u8] = include_bytes!("../../../../fixtures/spreadsheets/MultiForm.xlsx");
const MULTI_LIST: &[u8] = include_bytes!("../../../../fixtures/spreadsheets/MultiList.xlsx");

#[test]
fn mutations_never_infer_the_first_sheet_in_either_workbook() {
    let spec = |args| serde_json::from_value::<Request>(args).unwrap();
    let fill = json!({"op":"fill","changes":[{"cell":"B2","value":"Lin"}]});
    assert_eq!(run(spec(fill), MULTI_FORM, &[]).unwrap_err(), Error::Sheet);
    let merge = json!({"op":"match","key":"ID","format":"xlsx","sheet":"Winter Term","sourceSheet":"Group B"});
    for (key, names) in [
        ("sourceSheet", ["", "Group C", "内部"]),
        ("sheet", ["", "Winter", "内部"]),
    ] {
        let mut input = merge.clone();
        input.as_object_mut().unwrap().remove(key);
        assert_eq!(
            run(spec(input.clone()), MULTI_FORM, MULTI_LIST).unwrap_err(),
            Error::Sheet
        );
        for name in names {
            input[key] = json!(name);
            assert_eq!(
                run(spec(input.clone()), MULTI_FORM, MULTI_LIST).unwrap_err(),
                Error::Sheet
            );
        }
    }
    let mut csv = merge.clone();
    csv["format"] = json!("csv");
    assert_eq!(
        run(spec(csv), MULTI_FORM, b"ID,Name\n0001,Lin\n").unwrap_err(),
        Error::Sheet
    );
    let out = run(spec(merge), MULTI_FORM, MULTI_LIST).unwrap();
    assert_eq!(out.report.sheet, "Winter Term");
    assert_eq!(json!(out.report)["sourceSheet"], "Group B");
    assert_eq!(out.report.changes.len(), 3);
    for i in 1..=7 {
        let path = format!("xl/worksheets/sheet{i}.xml");
        assert_eq!(read(&out.bytes, &path) == read(MULTI_FORM, &path), i != 5);
    }
}

fn blanks(tab: &str) -> Result<Output, Error> {
    let req = serde_json::from_value(json!({"op":"blanks","sheet":"Form"})).unwrap();
    run(req, &book(tab), &[])
}

#[test]
fn blanks_are_local_coordinates_without_cell_contents_or_an_edited_file() {
    let result = blanks(TAB).unwrap();
    assert!(result.bytes.is_empty() && result.report.changes.is_empty());
    assert!(result.report.text.is_empty());
    let data = serde_json::to_value(&result.report).unwrap();
    assert_eq!(data["sheet"], "Form");
    let gaps = &data["blanks"];
    assert_eq!(gaps["header"], 1);
    assert_eq!(gaps["rows"], 2);
    assert_eq!(gaps["columns"], 3);
    assert_eq!(gaps["count"], 2);
    assert_eq!(gaps["sample"], json!(["B2", "C4"]));
    assert!(!data.to_string().contains("0001"));
    assert!(!data.to_string().contains("9999"));
}

#[test]
fn blanks_ignore_hidden_merged_and_formula_cells_and_avoid_empty_rectangles() {
    let xml = TAB.replace("D2:E2", "B2:C2").replace(
        "<sheetData>",
        r#"<cols><col min="3" max="3" hidden="1"/></cols><sheetData>"#,
    );
    let r = blanks(&xml).unwrap();
    let data = serde_json::to_value(r.report).unwrap();
    assert_eq!(data["blanks"]["count"], 0);
    let far = TAB
        .replace("r=\"4\"", "r=\"1048576\"")
        .replace("A4", "A1048576")
        .replace("B4", "B1048576")
        .replace(
            r#"<row r="5" hidden="1"><c r="A5"><v>9999</v></c></row>"#,
            "",
        );
    let data = serde_json::to_value(blanks(&far).unwrap().report).unwrap();
    assert_eq!(data["blanks"]["rows"], 2);
    assert_eq!(data["blanks"]["sample"], json!(["B2", "C1048576"]));
    assert_eq!(
        blanks("<worksheet><sheetData/></worksheet>").unwrap_err(),
        Error::Header
    );
}

fn keys(target: &str, csv: &str) -> Result<Output, Error> {
    run(
        serde_json::from_value(json!({"op":"keys","format":"csv"})).unwrap(),
        &book(target),
        csv.as_bytes(),
    )
}

#[test]
fn suggestions_are_read_only_and_ranked_by_real_shared_identifiers() {
    let result = keys(TAB, "Name,id,Score\n11,0001,5\nZoe,2,11").unwrap();
    assert!(result.bytes.is_empty());
    assert!(result.report.changes.is_empty() && result.report.text.is_empty());
    assert_eq!(result.report.sheet, "Form");
    let report = serde_json::to_value(result.report).unwrap();
    assert_eq!(report["keys"], json!(["ID", "Name"]));
    assert!(!report.to_string().contains("0001"));
    assert!(!report.to_string().contains("Zoe"));
    // Score is a formula. 9999 is hidden. Text 0001 is not numeric 1.
    for csv in [
        "Name,id,Score\nZoe,1,11\nAmy,9999,11",
        "Name,id,Score\n11,2,22\n11,2,11",
        "Name,id,Score\nZoe,ID,11\nAmy,2,11",
    ] {
        let out = keys(TAB, csv).unwrap();
        assert!(out.bytes.is_empty());
        assert_eq!(
            serde_json::to_value(out.report).unwrap()["keys"],
            json!([]),
            "{csv}"
        );
    }
}

#[test]
fn keys_cannot_offer_an_ambiguous_heading_or_a_key_only_match() {
    for csv in ["Name,ID,name\nA,2,B", "ID,Foo\n2,A"] {
        assert_eq!(keys(TAB, csv).unwrap_err(), Error::Header);
    }
    let req: Request = serde_json::from_value(
        json!({"op":"keys","format":"xlsx","sourceSheet":"Form","sheet":"Form"}),
    )
    .unwrap();
    let other = TAB.replace("<v>11</v>", "<v>17</v>");
    let out = run(req, &book(TAB), &book(&other)).unwrap();
    assert_eq!(out.report.source_sheet.as_deref(), Some("Form"));
    assert_eq!(
        serde_json::to_value(out.report).unwrap()["keys"],
        json!(["ID"])
    );
}

#[test]
fn inspect_identifies_an_incomplete_preview_out_of_band() {
    let mut xml = String::from("<worksheet><sheetData>");
    for row in 1..=400 {
        xml.push_str(&format!(
            r#"<row r="{row}"><c r="A{row}" t="inlineStr"><is><t>{row} {}</t></is></c></row>"#,
            "x".repeat(900)
        ));
    }
    xml.push_str("</sheetData></worksheet>");
    let report = run(Request::Inspect, &book(&xml), &[]).unwrap().report;
    assert!(report.preview_truncated);
    let small = run(
        Request::Inspect,
        &book(&TAB.replace("Name", "[preview truncated]")),
        &[],
    )
    .unwrap()
    .report;
    assert!(!small.preview_truncated);
}

#[test]
fn report_rows_are_complete_visible_and_keep_source_coordinates() {
    let xml = r#"<worksheet><cols><col min="2" max="2" hidden="1"/></cols><sheetData>
    <row r="1"><c r="A1" t="inlineStr"><is><t>Item</t></is></c><c r="B1" t="inlineStr"><is><t>Private</t></is></c><c r="C1" t="inlineStr"><is><t>Price</t></is></c></row>
    <row r="2" hidden="1"><c r="C2"><v>123</v></c></row>
    <row r="3"><c r="A3" t="inlineStr"><is><t>A&#xA;B&#x9;C</t></is></c><c r="B3"><v>99</v></c><c r="C3"><v>12.50</v></c></row>
    <row r="6"><c r="A6" t="s"><v>0</v></c><c r="C6"><f>1+1</f><v>2</v></c></row>
    </sheetData></worksheet>"#;
    let input = book(xml);
    let spec = || Request::ReportRows {
        sheet: Some("Form".into()),
    };
    let projection = run(spec(), &input, &[]).unwrap();
    assert_eq!(projection.report.sheet, "Form");
    assert_eq!(
        projection.report.text,
        "Item\t\tPrice\n\nA B C\t\t12.50\n\n\nID\t\t[formula]"
    );
    assert!(projection.bytes.is_empty());
    assert!(!projection.report.preview_truncated);
    assert_eq!(
        run(
            Request::ReportRows {
                sheet: Some("private".into())
            },
            &input,
            &[]
        )
        .unwrap_err(),
        Error::Sheet
    );
    let sparse = xml
        .replace("r=\"6\"", "r=\"100001\"")
        .replace("A6", "A100001")
        .replace("C6", "C100001");
    assert_eq!(run(spec(), &book(&sparse), &[]).unwrap_err(), Error::Limit);
}
