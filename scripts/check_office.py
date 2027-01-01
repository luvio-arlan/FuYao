"""Reopen exported Office archives. Optionally force a fresh LibreOffice calculation."""
import argparse
import subprocess
import xml.etree.ElementTree as ET
from decimal import Decimal
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from model_probe import Agent, library

S = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
SHEET = "xl/worksheets/sheet1.xml"


def generate(agent, operation, source, lens):
    reply = agent.skill(operation, materials=[{"name": "Winter & Spring.md", "text": source}],
                        lens=lens, language="en", export=True)
    data = bytes.fromhex(reply["file"])
    with ZipFile(BytesIO(data)) as archive:
        assert archive.testzip() is None
        assert len(archive.namelist()) == len(set(archive.namelist()))
        for name in archive.namelist():
            if name.endswith((".xml", ".rels")):
                ET.fromstring(archive.read(name))
    return data, reply


def text(element, prefix=S):
    return [t.text or "" for t in element.iter(prefix + "t")]


def check_sample(data, sort):
    """Verify cells exported by the app, independently of its task status."""
    with ZipFile(BytesIO(data)) as book:
        main = ET.fromstring(book.read(SHEET))
        refs = text(ET.fromstring(book.read("xl/worksheets/sheet2.xml")))
    cells = {c.get("r"): next(iter(text(c)), c.findtext(S + "v")) for c in main.iter(S + "c")}
    expected = {
        "unit_price": ["青禾纸业", "远达文具贸易商行", "晨光办公用品有限公司"],
        "landed": ["远达文具贸易商行", "晨光办公用品有限公司", "青禾纸业"],
    }
    if [cells.get(f"B{i}") for i in range(2, 5)] != expected[sort]:
        raise ValueError(f"wrong supplier order for {sort}")
    if sort == "landed" and [cells.get(c) for c in ("K2", "K3", "J4", "K4", "A4")] != [
            "5448.40", "6241.30", "待确认", "待确认", "待确认"]:
        raise ValueError("incorrect total or missing shipping treated as known")
    for name in ("quote_a_chenguang", "quote_b_yuanda", "quote_c_qinghe"):
        if f"{name}.txt 第 8 行" not in refs:
            raise ValueError("missing source in sample comparison")


def check_book(agent, name, lines, values):
    data, reply = generate(agent, "quotes", "Supplier: =2+2\nCurrency: USD\n" + lines, {"sort": "landed"})
    table = reply["table"]
    assert table["sortedBy"] == "landed"
    assert len(table["rows"]) == 1
    row = table["rows"][0]
    assert row["rank"] == 1, row
    assert row["currency"] == "USD"
    assert [c["text"] for c in row["cells"][-4:]] == values, row
    with ZipFile(BytesIO(data)) as archive:
        workbook = ET.fromstring(archive.read("xl/workbook.xml"))
        assert [s.get("name") for s in workbook.iter(S + "sheet")] == ["Quotes", "Sources"]
        titles = text(ET.fromstring(archive.read("xl/worksheets/sheet2.xml")))
        assert "Winter & Spring.md · line 4" in titles
        assert "Ranking" in titles and "Delivered total" in titles and "Ascending" in titles
        styles = ET.fromstring(archive.read("xl/styles.xml"))
        assert styles.find(f"{S}cellStyles/{S}cellStyle[@builtinId='0']") is not None
        main = ET.fromstring(archive.read(SHEET))
        assert "Delivered total" in text(main)
        supplier = main.find(f".//{S}c[@r='B2']")
        assert supplier.get("t") == "inlineStr" and text(supplier) == ["=2+2"]
        assert supplier.find(S + "f") is None
        expected = {c.get("r"): Decimal(c.findtext(S + "v"))
                    for c in main.iter(S + "c") if c.find(S + "f") is not None}
        assert len(expected) >= 3, name
    return data, expected


def check_doc(agent):
    source = ("## Sprint review\n- [x] TODO: Do not reproduce.\n"
              "- Action item: Design <5 screens & test. Owner: Amy Li. Due: Jan 4, 2027\n"
              "- [ ] Finalize the kit\n- Decision: Wait a week")
    data, reply = generate(agent, "todos", source, {"group": "owner"})
    assert reply["list"]["total"] == 2
    with ZipFile(BytesIO(data)) as archive:
        doc = " ".join(text(ET.fromstring(archive.read("word/document.xml")), W))
        for label in ("Meeting tasks", "2 tasks from 1 meeting", "Design <5 screens & test", "Amy Li",
                      "Jan 4, 2027", "Unassigned", "No due date", "Source · Winter & Spring.md · line 3"):
            assert label in doc, (label, doc)
        assert "Do not reproduce" not in doc
    return data


def recalculate(books):
    """Remove all cached formula results before opening in an isolated profile."""
    with TemporaryDirectory(prefix="fuyao-test-") as d:
        root = Path(d).resolve()
        out = root / "converted"
        out.mkdir()
        files = []
        for name, (data, _) in books.items():
            path = root / (name + ".xlsx")
            files.append(path)
            with ZipFile(BytesIO(data)) as original, ZipFile(path, "w") as fresh:
                for key in original.namelist():
                    part = original.read(key)
                    if key == SHEET:
                        tree = ET.fromstring(part)
                        for cell in tree.iter(S + "c"):
                            if cell.find(S + "f") is not None:
                                cell.remove(cell.find(S + "v"))
                        part = ET.tostring(tree, encoding="utf-8", xml_declaration=True)
                    fresh.writestr(key, part)
        subprocess.run(["soffice", "-env:UserInstallation=" + (root / "profile").as_uri(),
                        "--headless", "--convert-to", "xlsx", "--outdir", out, *files],
                       timeout=60, check=True, stdout=subprocess.PIPE)
        for path in files:
            expected = books[path.stem][1]
            with ZipFile(out / path.name) as book:
                sheet = ET.fromstring(book.read(SHEET))
                for address, value in expected.items():
                    cell = sheet.find(f".//{S}c[@r='{address}']")
                    assert cell is not None and cell.find(S + "f") is not None, address
                    actual = Decimal(cell.findtext(S + "v"))
                    assert abs(actual - value) < Decimal("0.0000001"), (path.name, address, actual, value)
        print(f"LibreOffice recalculated {sum(len(v) for _,v in books.values())} formulas correctly.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--debug", action="store_true")
    parser.add_argument("--recalculate", action="store_true")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    agent = Agent(library("debug" if args.debug else "release"), 8080, "offline")
    try:
        books = {}
        for name, lines, values in [
            ("half-cent", "Item,Qty,Unit Price (excl. tax),Tax\nA,1,0.005,0%\nB,1,0.005,0%\nShipping: Free",
             ["0.02", "0.00", "0.00", "0.02"]),
            ("two-rates", "Item,Qty,Unit price excl tax,Tax\nA,2,4.80,6.5%\nB,3,1.02,10%\nShipping: 1.23",
             ["12.66", "0.93", "1.23", "14.82"]),
            ("tax-included", "Item,Qty,Unit price incl tax,Tax\nA,210,10,13%\nShipping: USD 2.03",
             ["1,858.41", "241.59", "2.03", "2,102.03"]),
        ]:
            books[name] = check_book(agent, name, lines, values)
        doc = check_doc(agent)
        print("Reopened 3 XLSX and 1 DOCX. Amounts, source rows, formulas and English labels verified.")
        folder = Path(__file__).resolve().parents[1] / "fixtures/scenarios/scene3_quote_compare/material"
        inputs = [{"name": f.name, "text": f.read_text(encoding="utf-8")} for f in sorted(folder.glob("*.txt"))]
        for sort in ("unit_price", "landed"):
            reply = agent.skill("quotes", materials=inputs, lens={"sort": sort}, language="zh", export=True)
            check_sample(bytes.fromhex(reply["file"]), sort)
        print("Verified both sample rankings and missing shipping in two reopened workbooks.")
    finally:
        agent.close()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
        for name, (data, _) in books.items():
            (args.output / (name + ".xlsx")).write_bytes(data)
        (args.output / "tasks.docx").write_bytes(doc)
    if args.recalculate:
        recalculate(books)


if __name__ == "__main__":
    main()
