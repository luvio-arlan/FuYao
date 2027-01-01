"""Independent Excel interoperability test. Requires openpyxl and XlsxWriter.
Generate synthetic inputs with --make DIR. Verify an edited copy with --check FILE
or --check-tabs FILE.
No network access, no macros, no personal information.
"""
import argparse
import csv
from datetime import datetime
from pathlib import Path
from zipfile import ZipFile

import openpyxl
import xlsxwriter


def generate(folder):
    folder.mkdir(exist_ok=True, parents=True)
    with xlsxwriter.Workbook(folder / "Template.xlsx") as book:
        book.set_properties({"author": "FuYao", "created": datetime(2020, 1, 1)})
        sheet = book.add_worksheet("登记表")
        head = book.add_format({"bold": True, "font_color": "#FFFFFF", "bg_color": "#2361DD"})
        edit = book.add_format({"bg_color": "#EEF4FB", "bottom": 1, "bottom_color": "#D9E4F0"})
        sheet.write_row("A1", ["编号", "姓名", "小组", "说明", "序号"], head)
        sheet.set_column("A:C", 18)
        sheet.set_column("D:D", 32)
        for n, key in enumerate(["0001", "0002", "0003", "0004", "0005", "0006", "0088"], 1):
            sheet.write_string(n, 0, key)
            for col in range(1, 4):
                sheet.write_blank(n, col, None, edit)
            sheet.write_formula(n, 4, f"=ROW(A{n+1})-1", None, n)
        sheet.write_string("C3", "已分组")
        sheet.write_string("B5", "已有姓名")
        sheet.set_row(7, None, None, {"hidden": True})
        sheet.merge_range("A10:D10", "原件内容 · 请保留")
        sheet.freeze_panes(1, 1)
        sheet.data_validation("C2:C8", {"validate": "list", "source": ["一组", "二组", "已分组"]})
        sheet = book.add_worksheet("内部")
        sheet.write_string("B2", "此处不应出现在附件预览")
        sheet.hide()

    data = [
        ["小组", "编号", "说明", "姓名"],
        ["二组", "0004", "A, B & C", "不覆盖"],
        ["一组", "0001", "青少年项目", "林青"],
        ["二组", "0002", "Line 1\nLine 2", "Jamie"],
        ["一组", "0003", "=1+1", "许安"],
        ["二组", "0005", "保留前导零", "García"],
        ["二组", "0099", "来源独有", "不添加"],
    ]
    with open(folder / "Source.csv", "w", newline="", encoding="utf-8-sig") as out:
        csv.writer(out).writerows(data)

    b = openpyxl.Workbook()
    b.active.title = "名单"
    for row in data:
        b.active.append(row)
    b.active["C5"].data_type = "s"
    b.properties.creator = "FuYao"
    b.save(folder / "Source.xlsx")


    # The first visible sheet is a plausible but wrong destination. Every tab
    # has matching headers and IDs, including a hidden one.
    for filename, names in (
        ("MultiForm.xlsx", ["春季", "秋季", "短期", "冬季", "Winter Term", "夏季", "内部"]),
        ("MultiList.xlsx", ["Group A", "Group B", "内部"]),
    ):
        with xlsxwriter.Workbook(folder / filename) as book:
            book.set_properties({"author": "FuYao", "created": datetime(2020, 1, 1)})
            for name in names:
                tab = book.add_worksheet(name)
                tab.write_row("A1", ["ID", "Name", "Group"])
                if filename.startswith("MultiForm"):
                    tab.write_column("A2", ["0002", "0001"])
                    tab.write_string("C2", "留存")
                    tab.write_string("D1", name)
                    tab.write_formula("E2", "=1+1", None, 2)
                else:
                    tab.write_row("A2", ["0001", "林青" if name == "Group B" else "Jamie", name])
                    tab.write_row("A3", ["0002", "Avery", name])
                if name == "内部":
                    tab.hide()


def generate_quotes(folder):
    """Synthetic evidence inputs, including a hidden row, hidden sheet and cached formula."""
    folder.mkdir(exist_ok=True, parents=True)
    for vendor in ("Studio", "Press"):
        with xlsxwriter.Workbook(folder / f"{vendor}.xlsx") as book:
            book.set_properties({"author": "FuYao", "created": datetime(2020, 1, 1)})
            percent = book.add_format({"num_format": "0.00%"})
            custom = book.add_format({"num_format": "0.000%"})
            if vendor == "Studio":
                archive = book.add_worksheet("Archive")
                archive.write_row("A1", ["Item", "Quantity", "Unit price (excl. tax)", "Tax"])
                archive.write_row("A2", ["Rejected", 20, 0.01, "5%"])
            sheet = book.add_worksheet("Offer")
            sheet.write_row("A1", ["Supplier", vendor])
            sheet.write_row("A2", ["Currency", "USD"])
            sheet.write_row("A4", ["Item", "Qty", "Unit price excl tax", "Tax"])
            sheet.write_row("A5", ["Notebooks", 20, 4 if vendor == "Studio" else 5])
            sheet.write_number("D5", 0.05, percent)
            sheet.write_row("A6", ["Hidden item", 100, 99, "10%"])
            sheet.set_row(5, None, None, {"hidden": True})
            sheet.write_row("A7", ["Pens", 10, 2])
            sheet.write_number("D7", 0.10, custom)
            sheet.write_string("A9", "Shipping")
            if vendor == "Studio":
                sheet.write_number("B9", 12)
            else:
                sheet.write_formula("B9", "=6+6", None, 12)
            sheet.write_string("E10", "Private reference")
            sheet.set_column("E:E", 15, None, {"hidden": True})
            private = book.add_worksheet("Internal")
            private.write_string("A1", "Private memo")
            private.hide()


def verify_tabs(path):
    original = path.parent / "MultiForm.xlsx"
    before = openpyxl.load_workbook(original)
    copy = openpyxl.load_workbook(path)
    assert before.sheetnames == copy.sheetnames
    assert copy["内部"].sheet_state == "hidden"
    assert copy["春季"]["B2"].value is None
    target = copy["Winter Term"]
    assert [target[i].value for i in ("A2", "B2", "C2", "E2", "A3", "B3", "C3")] == [
        "0002", "Avery", "留存", "=1+1", "0001", "林青", "Group B",
    ]
    with ZipFile(original) as a, ZipFile(path) as b:
        assert set(a.namelist()) == set(b.namelist())
        assert [n for n in a.namelist() if a.read(n) != b.read(n)] == ["xl/worksheets/sheet5.xml"]
    print("Verified named source and destination, preserved all unrelated XLSX parts.")


def verify(path):
    original = path.parent / "Template.xlsx"
    before = openpyxl.load_workbook(original)
    book = openpyxl.load_workbook(path)
    assert book.sheetnames == before.sheetnames
    sheet = book["登记表"]
    assert sheet.freeze_panes == "B2"
    assert sheet.data_validations.count == 1
    assert book["内部"].sheet_state == "hidden"
    assert book["内部"]["B2"].value == before["内部"]["B2"].value
    assert sheet.row_dimensions[8].hidden
    assert "A10:D10" in sheet.merged_cells
    assert sheet["A10"].value == "原件内容 · 请保留"
    assert sheet["D4"].value == "=1+1" and sheet["D4"].data_type == "s"
    expected = [
        ("林青", "一组", "青少年项目"), ("Jamie", "已分组", "Line 1\nLine 2"),
        ("许安", "一组", "=1+1"), ("已有姓名", "二组", "A, B & C"), ("García", "二组", "保留前导零"),
        (None,) * 3, (None,) * 3,
    ]
    for row, vals in enumerate(expected, 2):
        assert sheet[f"A{row}"].value == before.active[f"A{row}"].value
        assert tuple(sheet[f"{c}{row}"].value for c in "BCD") == vals
        assert sheet[f"E{row}"].value == f"=ROW(A{row})-1"
        for c in "ABCDE":
            assert sheet[f"{c}{row}"].style_id == before.active[f"{c}{row}"].style_id
    with ZipFile(original) as a, ZipFile(path) as b:
        assert b.testzip() is None
        assert sorted(a.namelist()) == sorted(b.namelist())
        for n in a.namelist():
            if n != "xl/worksheets/sheet1.xml":
                assert a.read(n) == b.read(n), n
    print("Verified 13 edits, formulas, types, styling, data validation, hidden data and all other package parts.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--make", type=Path)
    group.add_argument("--check", type=Path)
    group.add_argument("--check-tabs", type=Path)
    args = parser.parse_args()
    if args.make:
        generate(args.make)
        generate_quotes(args.make)
    elif args.check_tabs:
        verify_tabs(args.check_tabs)
    else:
        verify(args.check)
