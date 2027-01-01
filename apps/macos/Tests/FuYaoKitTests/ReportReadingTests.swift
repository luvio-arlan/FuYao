import XCTest
@testable import FuYaoKit

@MainActor
final class ReportReadingTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var previous: AppLanguage!

    override func setUp() async throws {
        root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at:root, withIntermediateDirectories:true)
        _ = Prefs.shared
        previous = AppLanguage.usesEnglish ? .english : .chinese
        AppLanguage.apply(.english)
    }

    override func tearDown() async throws {
        AppLanguage.apply(previous)
        try? fm.removeItem(at:root)
    }

    private func report(_ kind: String) async throws -> TaskEngine {
        let input = URL(filePath: #filePath).appending(path:"../../../../../fixtures/english/\(kind)").standardized
        let files = try fm.contentsOfDirectory(at:input, includingPropertiesForKeys:nil).sorted{$0.path < $1.path}
        let e = TaskEngine(support:nil)
        e.voice.muted = true
        e.add(try files.map { url in
            let to = root.appending(path:url.lastPathComponent)
            try fm.copyItem(at:url,to:to)
            return to
        })
        e.submit(kind == "quotes" ? "Compare quotes by total" : "Extract meeting tasks")
        for _ in 0..<300 where e.busy {try await Task.sleep(for:.milliseconds(10))}
        XCTAssertNotNil(e.delivery)
        return e
    }

    func testVoiceCanInspectTaskByTaskWithoutEditingTheVerifiedDelivery() async throws {
        let e = try await report("todos")
        XCTAssertEqual(e.remark?.text,"7 tasks · 2 missing details")
        let original = try XCTUnwrap(e.delivery)
        let hash = MaterialFile.hashOnDisk(original.path), turn = e.turn
        for (ask,part) in [
            ("What's due first?","Confirm the accessible entrance"),
            ("Read the tasks","Ana Park"),
            ("Next task","Order 20 paint sets"),
            ("Where did that come from?","Workshop.md · line 6"),
            ("Previous task","accessible entrance"),
            ("Show missing details","delivery time"),
            ("Next","tactile sample"),
            ("Next","last"),
            ("Repeat that","tactile sample"),
            ("Stop reading","Stopped"),
        ] {
            e.submit(ask, source:"voice")
            XCTAssertFalse(e.busy,ask)
            XCTAssertTrue((e.answer?.text ?? e.notice?.text ?? "").localizedCaseInsensitiveContains(part),"\(ask) \(e.answer?.text ?? e.notice?.text ?? "nil")")
            XCTAssertEqual(e.turn,turn)
        }
        XCTAssertEqual(e.delivery,original)
        XCTAssertEqual(MaterialFile.hashOnDisk(original.path),hash)
        XCTAssertEqual(e.steps.map(\.verb),["read","save"])
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertNil(e.consent)
    }

    func testReadOnlyReportNavigationUsesSourceNamesAsDataAndExplainsMissingAmounts() async throws {
        let e = try await report("quotes")
        defer { e.reset() }
        let turn = e.turn
        XCTAssertTrue(e.remark?.text.contains("1 pending") == true)
        for (ask,part) in [("Which supplier is cheapest?", "Pine Press"),("哪些报价缺信息", "Lake Studio"),("读出处", "Lake Studio.txt"),("再读一遍", "Pending")] {
            e.submit(ask)
            XCTAssertTrue(e.answer?.text.contains(part)==true, "\(ask) \(e.answer?.text ?? "nil")")
            XCTAssertEqual(e.turn, turn)
        }
        XCTAssertEqual(e.egressBytes, 0)
        e.submit("What is 8 minus 3?")
        XCTAssertNil(e.reportReading)
        e.stop()
    }
}
