import Foundation

/// File-only requests never bind the desktop or hand the template to a
/// model. The worker returns an exact count and a bounded list of addresses.
extension TaskEngine {
    func inspectBlanks() async throws {
        guard interaction == .ask, !textOnly else { throw AX.Failure.refused }
        let options = materials.filter(\.isWorkbook)
        guard !options.isEmpty else {
            throw Brain.Refusal(text: L("请先添加要检查的 Excel 工作簿。", "Attach the Excel workbook to check."))
        }
        let scope = try AttachmentScope.resolve(transcript, available: options, workbook: true)
        let book = try await chooseAttachment(scope.files, source: true)
        guard let tab = try await chooseSheet(book, named: nil, source: true) else { throw WorkbookError(code:"sheet") }
        let revision = rev
        phase = .thinking
        route = .local
        talking = false
        _ = try? brain.call("clear")
        let task = Task.detached(priority: .userInitiated) {
            let bytes = try book.currentBytes()
            try Task.checkCancellation()
            let spec = try JSONSerialization.data(withJSONObject: ["op":"blanks", "sheet":tab])
            let result = try SheetBook.run(spec, workbook: bytes)
            guard result.report.sheet == tab, let blanks = result.report.blanks, result.bytes.isEmpty else {
                throw WorkbookError(code: "verification")
            }
            try Task.checkCancellation()
            guard MaterialFile.hashOnDisk(book.url.path) == book.sha256 else { throw WorkbookError(code: "changed") }
            return blanks
        }
        let gaps: SheetReport.Blanks
        do {
            gaps = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch let e as WorkbookError where ["header", "table"].contains(e.code) {
            throw Brain.Refusal(text: L("没有识别出表头和数据行，没法可靠地统计空白。",
                                        "I couldn’t identify a header and data rows to count blanks."))
        }
        try Task.checkCancellation()
        guard rev == revision, interaction == .ask, materials.contains(book) else { throw CancellationError() }
        let check = BlankCheck(sheet: tab, result: gaps)
        answer = Answer(text: check.description, outcome: .done, blankCheck: check)
        ledger.log("blank_cells_checked", ["count":gaps.count, "rows":gaps.rows])
    }
}

/// Group neighboring addresses on one row. Keep original A1 values for
/// speech and copy, with a separate compact visual representation.
public struct BlankCheck: Sendable, Equatable {
    public let sheet: String
    public let result: SheetReport.Blanks

    public var heading: String { L("\(sheet) · \(result.count) 个空白", "\(sheet) · \(result.count) blank cell\(result.count == 1 ? "" : "s")") }
    public var caption: String {
        L("已查 \(result.rows) 行可见数据，表头在第 \(result.header) 行。",
          "\(result.rows) visible row\(result.rows == 1 ? "" : "s") checked under header row \(result.header).")
    }

    var description: String {
        let first = L("「\(sheet)」有 \(result.count) 个空白单元格。", "“\(sheet)” has \(result.count) blank cell\(result.count == 1 ? "" : "s").")
        let remainder = result.count - result.sample.count
        let tail = remainder > 0 ? L("，另有 \(remainder) 个。", " and \(remainder) more.") : ""
        let addresses = result.sample.joined(separator: L("、", ", "))
        return [first, addresses + tail, caption].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension BlankCheck {
    public var ranges: String {
        var groups: [String] = []
        var start = "", previous = ""
        var currentRow = 0, column = 0
        func finish() {
            if !start.isEmpty { groups.append(previous == start ? start : start + ":" + previous) }
        }
        for cell in result.sample {
            // The Rust report supplies bounded, normalized A1 addresses.
            let letters = cell.utf8.prefix { $0 >= 65 && $0 <= 90 }
            guard (1...3).contains(letters.count), let row = Int(cell.dropFirst(letters.count)), row > 0 else { continue }
            let next = letters.reduce(0) { $0 * 26 + Int($1) - 64 }
            if row != currentRow || next != column + 1 {
                finish()
                start = cell
            }
            previous = cell
            currentRow = row
            column = next
        }
        finish()
        let more = result.count - result.sample.count
        if more > 0 { groups.append(L("另有 \(more) 个", "\(more) more")) }
        return groups.joined(separator: "   ")
    }
}
