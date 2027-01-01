import XCTest
import Observation
@testable import FuYaoKit

/// The compiler runs off the main actor. Capture the recovery file exactly
/// when the save reaches dispatch, before either readback can finish.
@MainActor
func captureInflight(_ engine: TaskEngine, to destination: URL) throws {
    let marker = try XCTUnwrap(engine.inflight)
    withObservationTracking {
        _ = engine.pendingVersions
    } onChange: {
        try? FileManager.default.copyItem(at: marker, to: destination)
    }
}

@MainActor
final class FileDeliveryTests: XCTestCase {
    private var directory: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        directory = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? fm.removeItem(at: directory) }

    private func sample(_ name: String = "private-project.txt") throws -> URL {
        let file = URL(filePath: #filePath).appending(path: "../../../../../fixtures/scenarios/scene3_quote_compare/material/quote_a_chenguang.txt").standardized
        let url = directory.appending(path: name)
        try fm.copyItem(at: file, to: url)
        return url
    }
    private func settle(_ e: TaskEngine) async throws {
        for _ in 0..<300 where e.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(e.busy)
    }

    func testCrashMarkerDisclosesNeitherTheCommandNorFileNames() async throws {
        let e = TaskEngine(support: directory)
        e.add([try sample()])
        let snapshot = directory.appending(path:"at-dispatch.json")
        try captureInflight(e, to: snapshot)
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        XCTAssertFalse(fm.fileExists(atPath: directory.appending(path:"inflight.json").path))
        try await settle(e)
        let bytes = try Data(contentsOf:snapshot)
        XCTAssertEqual(try JSONDecoder().decode([String:Int].self, from:bytes),["pending":2])
        XCTAssertLessThan(bytes.count, 200)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("core"))
        XCTAssertFalse(fm.fileExists(atPath: directory.appending(path: "inflight.json").path))
    }

    func testStopThenRepeatReallyCreatesTheFile() async throws {
        let e = TaskEngine(support: nil)
        e.add([try sample()])
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        e.stop()
        try await settle(e)
        XCTAssertNil(e.output)
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        try await settle(e)
        XCTAssertTrue(fm.fileExists(atPath: try XCTUnwrap(e.output).path))
    }

    func testChangedInputPreventsWritingAStaleReport() async throws {
        let u = try sample(), e = TaskEngine(support: nil)
        e.add([u])
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        try Data("edited".utf8).write(to: u, options: .atomic)
        try await settle(e)
        XCTAssertNil(e.output)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 1)
        XCTAssertNotEqual(e.steps.last?.status, .verified)
    }

    func testQuotesAndNewlinesAreLegalFileNames() async throws {
        let file = try sample("M&A \"abc\" && \n XYZ.txt")
        let e = TaskEngine(support: nil)
        e.add([file])
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        try await settle(e)
        XCTAssertEqual(e.steps.map(\.status), [.verified, .verified])
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    func testChangedFileAndSelectionPreventTrash() async throws {
        let e = TaskEngine(support: nil), u = try sample()
        e.add([u])
        e.submit("把这些文件移到废纸篓")
        XCTAssertNotNil(e.confirmation)
        try Data("mine".utf8).write(to: u, options: .atomic)
        e.answer(true)
        try await settle(e)
        XCTAssertEqual(try Data(contentsOf: u), Data("mine".utf8))
        XCTAssertNotEqual(e.steps.last?.status, .verified)
        e.reset()
        e.add([u])
        e.submit("把这些文件移到废纸篓")
        e.remove(try XCTUnwrap(e.materials.first))
        XCTAssertNil(e.confirmation)
    }

    func testWholeSetMoveRequiresMatchingCardinalityBeforeConfirmation() async throws {
        let files = try (1...4).map { try sample("item\($0).txt") }
        let e = TaskEngine(support: nil)
        e.add(files)
        e.submit("删除这三份报价", source: "voice")
        try await settle(e)
        XCTAssertNil(e.confirmation)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertTrue(e.notice?.text.contains("3") == true && e.notice?.text.contains("4") == true)
        e.submit("把这四个文件移到废纸篓", source: "voice")
        XCTAssertEqual(Set(try XCTUnwrap(e.confirmation?.items)), Set(files.map(\.lastPathComponent)))
        e.answer(false)
        try await settle(e)
        XCTAssertTrue(files.allSatisfy { fm.fileExists(atPath: $0.path) })
    }

    func testNegativeMoveDoesNotProduceAnyProposedFileAction() async throws {
        let e = TaskEngine(support: nil)
        e.add([try sample()])
        for text in ["这些文件不能删除", "这份文件我还没有删除", "把这些文件移到废纸篓之前，先问我"] {
            e.submit(text, source: "voice")
            try await settle(e)
            XCTAssertNil(e.confirmation, text)
            XCTAssertFalse(e.steps.contains { $0.verb == "trash" }, text)
        }
    }

    func testSymlinkCannotMasqueradeAsMaterial() async throws {
        let file = try sample(), link = directory.appending(path: "soft.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try MaterialFile(url: link))
    }
}
