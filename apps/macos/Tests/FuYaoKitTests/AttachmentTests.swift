import Foundation
import XCTest
@testable import FuYaoKit

@MainActor
final class AttachmentTests: XCTestCase {
    private func file(_ text: String = "one\ntwo", ext: String = "txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString).appendingPathExtension(ext)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testLineIndexPreservesEmptyRowsMultibyteTextAndAllSupportedNewlines() throws {
        let rows = (0..<2031).map { i in i % 8 == 0 ? "" : "\(i) 👩🏽‍🔧,扶摇,café" } + [""]
        // Avoid generating "\r" followed by "\n" around an empty row:
        // those two bytes denote a single Windows line ending.
        let endings = ["\r","\u{2028}","\r\n","\u{2029}","\n"]
        var source = ""
        for (i, row) in rows.enumerated() {
            source += row
            if i < rows.count - 1 { source += endings[(i/2) % endings.count] }
        }
        let doc = try MaterialFile(url: file(source))
        XCTAssertEqual(doc.text, rows.joined(separator: "\n"))
        XCTAssertEqual(doc.lineCount, rows.count)
        guard doc.lineCount == rows.count else { return }
        XCTAssertNil(doc.line(-1))
        XCTAssertNil(doc.line(rows.count))
        for i in rows.indices { XCTAssertEqual(doc.line(i), rows[i]) }
        XCTAssertEqual(doc.modelText, doc.text)
        XCTAssertFalse(doc.truncated)
    }

    func testExcerptKeepsWholeCharactersAndDisclosesTruncation() throws {
        let start = String(repeating: "A", count: 119999)
        let emoji = "👩🏽‍🔧"
        let exact = try MaterialFile(url: file(start + emoji))
        let more = try MaterialFile(url: file(start + emoji + "more"))
        XCTAssertEqual(more.modelText, exact.text)
        XCTAssertFalse(exact.truncated)
        XCTAssertTrue(more.truncated)
    }

    func testAQueuedUtteranceSeesOnlyTheCompleteBatch() async throws {
        let e = TaskEngine(support: nil)
        defer { e.reset() }
        let path = URL(filePath: #filePath).appending(path: "../../../../../fixtures/spreadsheets").standardized
        var urls = [URL]()
        for filename in ["Template.xlsx","Source.csv"] {
            let original = path.appending(path: filename)
            let ext = original.pathExtension
            let destination = try file("", ext: ext)
            try Data(contentsOf: original).write(to: destination)
            urls.append(destination)
        }
        XCTAssertTrue(e.attach(urls + urls))
        XCTAssertTrue(e.busy)
        XCTAssertFalse(e.yieldsToInput)
        e.submit("按编号填表")
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertTrue(e.materials.isEmpty)
        for _ in 0..<500 where e.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(e.busy)
        XCTAssertEqual(e.materials.map(\.url),urls)
        let output = try XCTUnwrap(e.delivery, e.notice?.text ?? "Missing copy")
        defer { try? FileManager.default.removeItem(at: output) }
        XCTAssertEqual(e.sheetReceipt?.report.changes.count,13)
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertTrue(try MaterialFile(url: output).text.contains("B2=\"林青\""))
    }

    func testPartialBatchDoesNotDispatchAnything() async throws {
        let e = TaskEngine(support: nil)
        let good = try file(), bad = try file("", ext: "xlsx")
        XCTAssertTrue(e.attach([good,bad]))
        e.submit("按编号填表")
        for _ in 0..<500 where e.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(e.busy)
        XCTAssertEqual(e.turn,0)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertTrue(e.materials.isEmpty)
        XCTAssertNotNil(e.notice)
        XCTAssertEqual(e.egressBytes,0)
    }

    func testCancelRejectsLateImportAndQueuedTextAndPreservesPreviousFiles() async throws {
        let e = TaskEngine(support: nil)
        let old = try file("old")
        e.add([old])
        XCTAssertTrue(e.attach([try file("discard")]))
        e.submit("按编号填表")
        e.submit("停")
        XCTAssertFalse(e.busy)
        XCTAssertTrue(e.attach([try file("keep")]))
        for _ in 0..<500 where e.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(e.materials.map(\.text), ["old", "keep"])
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.turn, 0)
        XCTAssertTrue(e.attach([try file("discard")]))
        e.reset()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(e.materials.isEmpty)
        XCTAssertFalse(e.busy)
    }

    func testVoiceSelectionAndRemovalStayLocalWithOriginalsIntact() async throws {
        let e = TaskEngine(support: nil)
        let urls = [try file("A"),try file("B")]
        var reads = 0, events = [Guide]()
        e.onGuide = { events.append($0) }
        e.selectedFiles = { reads += 1; return urls }
        e.submit("使用选中的文件", source: "voice")
        for _ in 0..<500 where e.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(e.materials.map(\.url),urls)
        e.submit("List attachments", source: "voice")
        XCTAssertEqual(events.last, .listFiles)
        e.submit("移除最后一个附件", source: "voice")
        XCTAssertEqual(e.materials.map(\.url),[urls[0]])
        e.submit("Clear attachments", source: "voice")
        XCTAssertTrue(e.materials.isEmpty)
        e.submit("添加文件", source: "voice")
        XCTAssertEqual(events.last, .chooseFiles)
        XCTAssertEqual(reads,1)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.egressBytes,0)
        for (i, u) in urls.enumerated() { XCTAssertEqual(try String(contentsOf:u,encoding:.utf8),i == 0 ? "A" : "B") }
    }

    func testDocumentProcessingCost() throws {
        guard ProcessInfo.processInfo.environment["FUYAO_IMPORT_PERF"] == "1" else {
            throw XCTSkip("Set FUYAO_IMPORT_PERF=1 for the synthetic document benchmark.")
        }
        let row = "00892,测试,book review,2026-12-31,00147812,export\n"
        let rows = 100_000
        let path = try file(String(repeating: row, count: rows), ext: "csv")
        for pass in 1...3 {
            let t0 = Ledger.now
            let m = try MaterialFile(url: path)
            let t1 = Ledger.now
            let count = m.lineCount
            let t2 = Ledger.now
            XCTAssertEqual(count, rows + 1)
            let body = m.modelText
            let t3 = Ledger.now
            XCTAssertEqual(body.count,120_000)
            print("DOC pass=\(pass) bytes=\(m.text.utf8.count) load_ms=\(t1-t0) metadata_ms=\(t2-t1) excerpt_ms=\(t3-t2)")
        }
    }
}
