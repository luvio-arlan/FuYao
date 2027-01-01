import XCTest
@testable import FuYaoKit

@MainActor
final class LedgerTests: XCTestCase {
    private let fm = FileManager.default
    private var directory: URL!
    private var file: URL { directory.appending(path: "ledger.jsonl") }

    override func setUp() async throws {
        directory = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try fm.removeItem(at: directory) }

    private func rows(_ url: URL) throws -> [[String: Any]] {
        try Data(contentsOf: url).split(separator: 10).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
    }

    func testOrderingAcrossBurstsAndRuns() async throws {
        let log = Ledger(url: file)
        for i in 1...4 {
            log.begin("t\(i)")
            for n in 1...1300 {
                log.log("observation_verified", ["action_id": "a\(n)", "evidence": "readback"])
                if n % 300 == 0 { await Task.yield() }
            }
        }
        log.flush()
        let entries = try rows(file)
        XCTAssertEqual(entries.count, 5200)
        for i in entries.indices {
            XCTAssertEqual(entries[i]["seq"] as? Int, i % 1300 + 1)
            XCTAssertEqual(entries[i]["task_id"] as? String, "t\(i / 1300 + 1)")
        }
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    func testAllowlistedMetadataOnlyAndNoCredentialsOrContent() async throws {
        let log = Ledger(url: file)
        log.log("model_request", ["prompt": "SECRET query", "host": "SECRET.internal", "path": "/tmp/SECRET",
                                  "model": "SECRET", "local": true, "bytes": 73, "data": ["private": "SECRET"]])
        log.log("model_usage", ["input": 1234, "cached": 100, "output": 10, "bytes": "SECRET"])
        log.log("task_report", ["verified": ["a1","a2"], "needs_review": [String](), "failed_or_unexecuted": ["a3"]])
        log.flush()
        let all = try rows(file)
        XCTAssertEqual(all.count, 3)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("SECRET"))
        let params = try XCTUnwrap(all.first?["data"] as? [String: Any])
        XCTAssertEqual(params["bytes"] as? Int, 73)
        XCTAssertTrue(params["local"] as? Bool == true)
        let report = try XCTUnwrap(all.last?["data"] as? [String: Any])
        XCTAssertEqual(report["verified"] as? [String], ["a1","a2"])
    }

    func testNeverAppendsToSymlinksOrHardLinks() async throws {
        for hard in [false,true] {
            let target = directory.appending(path: UUID().uuidString)
            let data = Data("leave intact".utf8)
            try data.write(to: target)
            if hard { try fm.linkItem(at: target, to: file) }
            else { try fm.createSymbolicLink(at: file, withDestinationURL: target) }
            let log = Ledger(url: file)
            log.log("cancel_requested")
            log.flush()
            XCTAssertEqual(try Data(contentsOf: target), data)
            XCTAssertFalse(log.clearFiles())
            XCTAssertEqual(try Data(contentsOf: target), data)
            try fm.removeItem(at: file)
        }
    }

    func testRecordingIsOptionalAndErasureDoesNotResurrectPendingWrites() async throws {
        let log = Ledger(url: file, recording: false)
        log.log("panel_visible")
        log.flush()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertEqual(log.events.count, 1)
        log.recording = true
        log.log("cancel_requested")
        XCTAssertTrue(log.clearFiles())
        try await Task.sleep(for: .milliseconds(100))
        log.flush()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        log.log("panel_visible")
        log.recording = false
        log.log("cancel_requested")
        log.flush()
        XCTAssertEqual(try rows(file).compactMap { $0["name"] as? String }, ["panel_visible"])
    }

    func testRotationRetainsWholeRecentLinesAndNeverGrowsWithoutBound() async throws {
        let log = Ledger(url: file, maxBytes: 1_024)
        for _ in 1...120 { log.log("cancel_requested") }
        log.flush()
        let current = try rows(file)
        let backup = try XCTUnwrap(log.previous)
        let former = try rows(backup)
        XCTAssertLessThanOrEqual(try Data(contentsOf: file).count, 1_024)
        XCTAssertLessThanOrEqual(try Data(contentsOf: backup).count, 1_024)
        XCTAssertEqual(current.last?["seq"] as? Int, 120)
        XCTAssertEqual((former.last?["seq"] as? Int).map { $0 + 1 }, current.first?["seq"] as? Int)
        XCTAssertTrue(log.clearFiles())
        XCTAssertFalse(fm.fileExists(atPath: file.path) || fm.fileExists(atPath: backup.path))
    }
}
