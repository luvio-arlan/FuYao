import XCTest
@testable import FuYaoKit

@MainActor
final class WorkbookTests: XCTestCase {
    private var directory: URL!
    private var book: URL!
    private var source: URL!
    private var xlsx: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        directory = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = URL(filePath: #filePath).appending(path: "../../../../../fixtures/spreadsheets").standardized
        for name in ["Template.xlsx","Source.csv","Source.xlsx"] {
            try fm.copyItem(at: original.appending(path: name), to: directory.appending(path: name))
        }
        book = directory.appending(path: "Template.xlsx")
        source = directory.appending(path: "Source.csv")
        xlsx = directory.appending(path: "Source.xlsx")
    }

    override func tearDown() async throws { try? fm.removeItem(at: directory) }

    private func settle(_ e: TaskEngine) async throws {
        for _ in 0..<300 {
            if !e.busy || e.confirmation != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out in \(e.phase) with \(e.current)")
    }

    private func fill(_ e: TaskEngine, _ command: String = "按编号填表") async throws -> SheetReview {
        e.submit(command)
        try await settle(e)
        XCTAssertNil(e.consent)
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertEqual(e.current.last?.status, .verified, "\(e.notice?.text ?? "")")
        return try XCTUnwrap(e.sheetReceipt)
    }

    func testNamedMatchesBypassModelsWithMultipleAttachments() async throws {
        let e = TaskEngine(support: nil)
        let original = try Data(contentsOf: book)
        e.add([xlsx,source,book])
        for (line,name) in [
            ("请按编号把 Source.csv 里的对应行填入 Template.xlsx 这份登记表，保留已有的内容。","Source.csv"),
            ("Fill Template.xlsx from source.XLSX by 编号, keep existing values.","Source.xlsx")
        ] {
            let start = Ledger.now
            let copy = try await fill(e,line)
            print("SHEET offline \(name) ms=\(Int(Ledger.now - start))")
            XCTAssertFalse(copy.proposedByModel)
            XCTAssertEqual(copy.source,name)
            XCTAssertEqual(copy.target,book.lastPathComponent)
            XCTAssertEqual(copy.report.changes.count,13)
            XCTAssertTrue(try MaterialFile(url: copy.destination).text.contains("B2=\"林青\""))
            XCTAssertEqual(try Data(contentsOf: book),original)
            XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
        }
    }

    func testExplicitNamesDoNotFallBackToOtherFiles() async throws {
        let e = TaskEngine(support: nil)
        e.add([source,book])
        for line in ["按编号把 Missing.csv 填入 Template.xlsx","Fill Missing.xlsx from Source.csv by 编号"] {
            e.submit(line)
            try await settle(e)
            XCTAssertNil(e.delivery)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertNil(e.consent)
            XCTAssertNotNil(e.notice)
        }
        let folder = directory.appending(path: "other")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let other = folder.appending(path: "SOURCE.CSV")
        try fm.copyItem(at: source, to: other)
        e.add([other])
        e.submit("按编号把 Source.csv 填入 Template.xlsx")
        try await settle(e)
        XCTAssertNil(e.delivery)
        XCTAssertTrue(e.steps.isEmpty)
    }

    // Exercise the real model path through the gate without sending the fixture.
    private func review(_ e: TaskEngine, direct: Bool = false) async throws -> SheetReview {
        await e.pilot?.value
        e.begin("Fill from the attached files", source: "keyboard")
        e.phase = .working
        e.pilot = Task {
            defer { if !Task.isCancelled { e.phase = .idle } }
            var params: [String:Any] = ["name": "Template.xlsx"]
            if direct { params["sheet"] = "登记表"; params["changes"] = [["cell": "B2", "value": "Lin"]] }
            else { params["key"] = "编号"; params["source"] = "Source.csv" }
            _ = try? await e.modelSheet(params, operation: direct ? "fill_cells" : "fill_sheet", inspected: ["Template.xlsx"], permitted: AttachmentScope(e.materials))
        }
        try await settle(e)
        XCTAssertEqual(e.current.last?.status, .waiting, "\(e.notice?.text ?? "")")
        XCTAssertNil(e.sheetReceipt)
        return try XCTUnwrap(e.confirmation?.sheet)
    }

    func testInspectSkipsHiddenContentAndFormulaResults() throws {
        let m = try MaterialFile(url: book)
        XCTAssertTrue(m.text.contains("登记表"))
        XCTAssertTrue(m.text.contains("A2=\"0001\""))
        XCTAssertTrue(m.text.contains("E2=\"[formula]\""))
        XCTAssertFalse(m.text.contains("此处不应"))
        XCTAssertFalse(m.text.contains("0088"))
        XCTAssertThrowsError(try SheetBook.inspect(Data("not a workbook".utf8)))
    }

    func testJoinAndUndoForBothRealSpreadsheetEncoders() async throws {
        for input in [source!, xlsx!] {
            let original = try Data(contentsOf: book)
            let e = TaskEngine(support: nil)
            e.add([input, book])
            let r = try await fill(e, input == xlsx ? "Match rows by 编号" : "按编号填表")
            XCTAssertEqual(r.report.stats.matched, 5)
            XCTAssertEqual(r.report.stats.unused, 1)
            XCTAssertEqual(r.report.stats.missing, 1)
            XCTAssertEqual(r.report.stats.missingRows, [7])
            XCTAssertEqual(r.report.stats.unusedRows, [7])
            XCTAssertEqual(Set(r.report.stats.preservedCells ?? []), Set(["B5", "C3"]))
            XCTAssertTrue(r.report.stats.spokenGaps.contains("C3"))
            XCTAssertEqual(r.report.stats.kept, 2)
            XCTAssertEqual(r.report.changes.count, 13)
            XCTAssertEqual(r.report.changes.first?.source, "D3")
            XCTAssertEqual(r.report.changes.first?.value, "林青")
            XCTAssertFalse(r.proposedByModel)
            XCTAssertTrue(fm.fileExists(atPath: r.destination.path))
            XCTAssertEqual(e.notice?.text, r.summary)
            XCTAssertEqual(e.output, r.destination)
            XCTAssertEqual(e.current.map(\.status), [.verified], "\(e.current)")
            let copy = try MaterialFile(url: r.destination)
            XCTAssertTrue(copy.text.contains("D4=\"=1+1\""))
            XCTAssertTrue(copy.text.contains("C3=\"已分组\""))
            XCTAssertTrue(copy.text.contains("B5=\"已有姓名\""))
            XCTAssertEqual(try Data(contentsOf: book), original)
            let savedMs = e.current.first?.elapsed
            e.undo()
            try await settle(e)
            XCTAssertEqual(e.steps.first?.elapsed, savedMs)
            XCTAssertNotNil(e.notice)
            XCTAssertNil(e.output)
            XCTAssertNil(e.sheetReceipt)
            XCTAssertFalse(fm.fileExists(atPath: r.destination.path))
            XCTAssertEqual(try Data(contentsOf: book), original)
        }
    }

    func testDirectCellWritesKeepLeadingZerosAndNeverOverwrite() async throws {
        let e = TaskEngine(support: nil)
        e.add([book])
        let r = try await fill(e,"B2填入林青，D2填入「00015」")
        XCTAssertEqual(r.report.changes.map(\.value), ["林青","00015"])
        let english = try await fill(e,"Fill cell B2 with “Sam, Jr.”")
        XCTAssertEqual(english.report.changes.map(\.value), ["Sam, Jr."])
        XCTAssertNotEqual(english.destination, r.destination)
        XCTAssertTrue(fm.fileExists(atPath: r.destination.path))
        e.undo()
        try await settle(e)
        XCTAssertEqual(e.sheetReceipt, r)
        XCTAssertFalse(fm.fileExists(atPath: english.destination.path))
    }

    func testModelWritesRequireASeparateCommitBoundToThePreview() async throws {
        let e = TaskEngine(support: nil)
        e.add([book])
        let r = try await review(e, direct: true)
        XCTAssertTrue(r.proposedByModel)
        XCTAssertFalse(fm.fileExists(atPath: r.destination.path))
        e.answer(false)
        try await settle(e)
        XCTAssertNil(e.output)
        XCTAssertFalse(fm.fileExists(atPath: r.destination.path))
        let approval = try await review(e, direct: true)
        e.submit("confirm", source: "voice")
        try await settle(e)
        XCTAssertEqual(e.sheetReceipt, approval)
        XCTAssertEqual(e.output, approval.destination)
        XCTAssertTrue(fm.fileExists(atPath: approval.destination.path))
    }

    func testAllOrNothingForMixedOccupiedAndBlank() async throws {
        let e = TaskEngine(support: nil)
        e.add([book])
        e.submit("B2填入小李，A2填入覆盖")
        try await settle(e)
        XCTAssertNil(e.output)
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(e.notice?.text, WorkbookError(code: "occupied").localizedDescription)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 3)
    }

    func testApprovalNeverOverwritesAnotherFileAndIsInvalidAfterInputDrift() async throws {
        let e = TaskEngine(support: nil)
        e.add([book, source])
        let r = try await review(e)
        let other = Data("my document".utf8)
        try other.write(to: r.destination)
        e.answer(true)
        try await settle(e)
        XCTAssertNil(e.output)
        XCTAssertEqual(try Data(contentsOf: r.destination), other)
        XCTAssertNotEqual(e.current.last?.status, .verified)
        let second = try await review(e)
        XCTAssertNotEqual(second.destination, r.destination)
        try Data("changed".utf8).write(to: source)
        e.answer(true)
        try await settle(e)
        XCTAssertNil(e.output)
        XCTAssertFalse(fm.fileExists(atPath: second.destination.path))
        XCTAssertNotEqual(e.current.last?.status, .verified)
    }

    func testUndoDoesNotDeleteACopyEditedByTheUser() async throws {
        let e = TaskEngine(support: nil)
        e.add([book, source])
        let r = try await fill(e)
        let other = try Data(contentsOf: xlsx)
        try other.write(to: r.destination, options: .atomic)
        e.undo()
        try await settle(e)
        XCTAssertEqual(try Data(contentsOf: r.destination), other)
        XCTAssertNotEqual(e.current.last?.status, .verified)
    }

    func testReceiptCommandsUseOnlyTheVerifiedCopyAndKeepTheSameTurn() async throws {
        let e = TaskEngine(support: nil)
        e.add([source, book])
        let report = try await fill(e)
        let turn = e.turn
        var opened = [URL](), revealed = [URL](), panels = [Guide]()
        e.presentFile = { url, reveal in
            if reveal { revealed.append(url) } else { opened.append(url) }
            return true
        }
        e.onGuide = { panels.append($0) }
        e.submit("查看明细", source: "voice")
        e.submit("下一页明细")
        e.submit("Show unmatched rows")
        e.submit("Hide details")
        XCTAssertEqual(panels, [.showDetails, .nextEdits, .showGaps, .hideDetails])
        e.submit("Open the copy.", source: "voice")
        await e.deliveryTask?.value
        XCTAssertEqual(opened, [report.destination])
        e.submit("在访达中显示副本")
        await e.deliveryTask?.value
        XCTAssertEqual(revealed, [report.destination])
        XCTAssertEqual(e.turn, turn)
        XCTAssertEqual(e.egressBytes, 0)
        e.submit("撤销这次填写", source: "voice")
        try await settle(e)
        XCTAssertFalse(fm.fileExists(atPath: report.destination.path))
        e.submit("打开副本")
        await e.deliveryTask?.value
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: book.path))
    }

    func testNoFallbackFromAnUnknownUndoOrChangedDelivery() async throws {
        let e = TaskEngine(support: nil)
        e.add([source, book])
        let r = try await fill(e)
        e.undo("not-a-real-step")
        try await settle(e)
        XCTAssertTrue(fm.fileExists(atPath: r.destination.path))
        e.presentFile = { _, _ in XCTFail("Do not open a changed file"); return false }
        try Data("External edits".utf8).write(to: r.destination)
        e.submit("打开副本")
        await e.deliveryTask?.value
        XCTAssertEqual(e.notice?.kind, .attention)
        try fm.removeItem(at: r.destination)
        try fm.createSymbolicLink(at: r.destination, withDestinationURL: book)
        e.submit("Open the copy")
        await e.deliveryTask?.value
        XCTAssertEqual(e.notice?.kind, .attention)
    }

    func testOpeningIsCancelledByNewTaskAndCantUseAnOlderResult() async throws {
        let e = TaskEngine(support: nil)
        e.add([source, book])
        _ = try await fill(e)
        e.presentFile = { _, _ in XCTFail("Expired receipt"); return false }
        e.submit("打开副本")
        let task = e.deliveryTask
        e.submit("Stop")
        await task?.value
        e.submit("显示输入框")
        try await settle(e)
        e.submit("打开副本")
        await e.deliveryTask?.value
        XCTAssertNil(e.delivery)
        XCTAssertNotNil(e.notice)
    }

    func testCancellingBeforePreparationCannotOfferAStaleCopy() async throws {
        let e = TaskEngine(support: nil)
        e.add([book, source])
        e.submit("按编号填表")
        e.stop()
        await e.pilot?.value
        XCTAssertFalse(e.busy)
        XCTAssertNil(e.confirmation)
        XCTAssertNil(e.output)
        XCTAssertTrue(e.steps.isEmpty)
    }
}
