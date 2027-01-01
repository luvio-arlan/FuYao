import CoreFFI
import Foundation

/// The values below always come from the workbook re-opened by the core.
/// In particular, the UI never uses a model's summary to populate this review.
public struct SheetReport: Decodable, Sendable, Equatable {
    public struct Change: Decodable, Sendable, Equatable, Identifiable {
        public let cell: String
        public let value: String
        public let source: String?
        public var id: String { cell }
    }
    public struct Stats: Decodable, Sendable, Equatable {
        public let matched, missing, unused, kept, blocked: Int
        public let missingRows, unusedRows: [Int]?
        public let preservedCells, skippedCells: [String]?
    }
    public let text: String
    public let previewTruncated: Bool?
    public let sheets: [String]
    public let sheet: String
    public let sourceSheet: String?
    public let changes: [Change]
    public let stats: Stats
    public struct Blanks: Decodable, Sendable, Equatable {
        public let header, rows, columns, count: Int
        public let sample: [String]
    }
    public let blanks: Blanks?
    public let keys: [String]?
}

public struct SheetReview: Equatable, Sendable {
    public let target: String
    public let source: String?
    public let key: String?
    public let destination: URL
    public let report: SheetReport
    public let proposedByModel: Bool
}

struct WorkbookError: LocalizedError, Equatable {
    let code: String
    var errorDescription: String? {
        switch code {
        case "protected": L("工作表受保护，请换用可编辑的模板。", "This sheet is protected. Choose an editable template.")
        case "external": L("这份工作簿含有外部链接，请先另存为仅包含本地数据的副本。", "The workbook has external links. Use a copy with local data only.")
        case "unsupported": L("只支持没有宏、嵌入程序或数字签名的 .xlsx 文件。", "Use a standard .xlsx file without macros, embedded programs, or digital signatures.")
        case "limit": L("表格超出处理范围。请把文件拆到 20 MB 以内，每次最多填写 5,000 个单元格。", "Split the workbook into smaller files, up to 20 MB and 5,000 edits per batch.")
        case "address": L("请用 A1、B2 这样的单元格地址，一次只写一个位置。", "Use a single cell address such as A1 or B2 for each edit.")
        case "value": L("有单元格的内容无法原样保存。请检查空值、特殊字符和过长的数字。", "A value cannot be saved exactly. Check for blanks, special characters or long numbers.")
        case "hidden": L("目标在隐藏的行或列中，请改用可见的单元格。", "A target is hidden. Choose a visible cell.")
        case "sheet": L("找不到指定的可见工作表，请核对工作表名。", "Check the worksheet name. Only visible sheets can be filled.")
        case "table": L("读不了来源表，请换用 CSV、TSV 或 Excel 文件。", "Use a CSV, TSV or Excel file as the source.")
        case "merged": L("目标位于合并单元格或数组公式范围内，已停止填写。", "A target is part of a merged area or array formula. No changes made.")
        case "occupied": L("目标单元格已有内容或公式。请指定空白单元格。", "A target already contains data or a formula. Choose a blank cell.")
        case "duplicate": L("同一个位置出现了两次，请为每个位置保留一个值。", "A cell was specified twice. Keep one value per cell.")
        case "header": L("请检查两份表的列名，至少有一个同名数据列，且列名不能重复。", "Check for duplicate headings. Both sheets need at least one shared data column.")
        case "key": L("找不到能匹配的编号列。请核对两份表里的列名和编号。", "Check that the key column exists in both tables and contains identifiers.")
        case "ambiguous": L("匹配列或编号有重复，无法确定对应关系。请先去重。", "The key heading or an identifier is repeated. Resolve duplicates before matching.")
        case "no_changes": L("没有可填写的空格。请核对两份表中的编号和列名。", "No matching blank cells. Check the IDs and headings in both tables.")
        case "verification": L("回读结果和预期不一致，没有生成文件。", "Readback did not match the proposed edits. No file was saved.")
        case "changed": L("原文件有变化，请重新添加最新版本。", "A source file has changed. Attach the latest version.")
        default: L("无法读取工作簿。请先用 Excel 打开并另存为 .xlsx。", "Could not read this workbook. Save a fresh .xlsx copy with Excel.")
        }
    }
}

struct SheetBook: Sendable {
    let report: SheetReport
    let bytes: Data
    private struct Reply: Decodable { let ok: SheetReport?; let error: String? }

    static func inspect(_ data: Data) throws -> SheetReport {
        try run(Data(#"{"op":"inspect"}"#.utf8), workbook: data).report
    }

    static func run(_ spec: Data, workbook: Data, source: Data = Data()) throws -> SheetBook {
        let response = spec.withUnsafeBytes { request in
            workbook.withUnsafeBytes { book in
                source.withUnsafeBytes { src in
                    fuya_sheet_call(request.bindMemory(to: UInt8.self).baseAddress, request.count,
                                    book.bindMemory(to: UInt8.self).baseAddress, book.count,
                                    src.bindMemory(to: UInt8.self).baseAddress, src.count)
                }
            }
        }
        defer { fuya_sheet_free(response) }
        guard let raw = response.json else { throw WorkbookError(code: "internal") }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(bytes: raw, count: strlen(raw)))
        guard let report = reply.ok else { throw WorkbookError(code: reply.error ?? "internal") }
        if report.changes.isEmpty, response.len == 0 { return SheetBook(report: report, bytes: Data()) }
        guard let bytes = response.bytes, (1...20_000_000).contains(response.len),
              !report.changes.isEmpty else { throw WorkbookError(code: "verification") }
        return SheetBook(report: report, bytes: Data(bytes: bytes, count: response.len))
    }
}
