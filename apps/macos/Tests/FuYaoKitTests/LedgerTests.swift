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

    #if DEBUG || FUYAO_DEV
    func testIndependentDraftCountsStayInV2AndContainNoFieldContent() async throws {
        let log = Ledger(url:file)
        log.begin("sample")
        log.beginRevision(1,submittedAt:Ledger.now)
        log.draftOracle(saved:true,sends:0,saves:2,titleMatches:true,titleEmpty:false,otherUnchanged:true)
        log.log("test",["title_matches":false,"saves":2,"title_empty":true,"other_unchanged":true])
        log.flush()
        let trace = try rows(directory.appendingPathComponent("ledger.v2.jsonl"))
        let row = try XCTUnwrap(trace.first { $0["name"] as? String == "draft_oracle" })
        let data = try XCTUnwrap(row["data"] as? [String:Any])
        XCTAssertEqual(data["outcome"] as? String,"saved")
        XCTAssertEqual(data["writes"] as? Int,0)
        XCTAssertEqual(data["saves"] as? Int,2)
        XCTAssertEqual(data["title_matches"] as? Bool,true)
        XCTAssertEqual(data["title_empty"] as? Bool,false)
        XCTAssertEqual(data["other_unchanged"] as? Bool,true)
        XCTAssertEqual(data.count,6)
        let old = try rows(file)
        XCTAssertEqual(old.count,1)
        XCTAssertTrue((old.first?["data"] as? [String:Any])?.isEmpty == true)
    }
    #endif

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

    func testLateReceiptsStayWithOriginalRevisionAndV1StaysReadable() async throws {
        let log = Ledger(url: file)
        let trace = directory.appending(path: "ledger.v2.jsonl")
        log.begin("task")
        log.beginRevision(1, submittedAt: Ledger.now)
        let request = log.queueRequest()
        log.log("model_request", ["bytes": 4, "prompt": "SECRET"], request: request)
        log.log("intent_emitted", ["action_id": "a1"])
        log.dispatched("a1", correlation: 73)
        log.trace("platform_submit", ["action_id": "a1"])
        log.log("cancel_requested")
        log.beginRevision(3, submittedAt: Ledger.now)
        log.trace("model_end", ["status": "cancelled"], request: request)
        log.log("platform_accepted", ["action_id": "a1"])
        log.trace("readback_begin", ["action_id": "a1"])
        log.trace("readback_end", ["action_id": "a1", "ms": 3])
        log.log("observation_verified", ["action_id": "a1"])
        log.log("goal_checked", ["evidence": "draft", "checked": 2, "total": 2, "outcome": "done"])
        log.trace("answer_ready", ["outcome": "done"])
        log.log("task_report", ["verified": ["a1"], "needs_review": [String](), "failed_or_unexecuted": [String]()])
        log.trace("answer_view", ["outcome": "done"])
        log.flush()
        let legacy = try rows(file)
        XCTAssertTrue(legacy.allSatisfy { $0["v"] as? Int == 1 && $0["instr_rev"] == nil })
        XCTAssertFalse(legacy.contains { $0["name"] as? String == "model_end" })
        let all = try rows(trace)
        XCTAssertEqual(all.compactMap { $0["seq"] as? Int }, Array(1...17))
        XCTAssertEqual(Set(all.compactMap { $0["session_id"] as? String }).count, 1)
        XCTAssertEqual(all.compactMap { $0["instr_rev"] as? Int }, [1,1,1,1,1,1,1,3,1,1,1,1,1,3,3,3,3])
        XCTAssertTrue(all.allSatisfy { $0["v"] as? Int == 2 })
        XCTAssertEqual(all.compactMap { ($0["data"] as? [String: Any])?["corr_id"] as? Int }, Array(repeating: 73, count: 6))
        XCTAssertEqual(all.compactMap { ($0["data"] as? [String: Any])?["request_id"] as? Int }, [1,1,1])
        XCTAssertFalse(try String(contentsOf: trace, encoding: .utf8).contains("SECRET"))
        XCTAssertEqual(try fm.attributesOfItem(atPath: trace.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(Set(log.recordedFiles()), [file, trace])
        if let dest = ProcessInfo.processInfo.environment["FUYAO_TEST_TRACE"] {
            try fm.copyItem(at: trace, to: URL(filePath: dest))
        }
        XCTAssertTrue(log.clearFiles())
        XCTAssertTrue(log.recordedFiles().isEmpty)
    }

    func testTracingHonorsOptOutAndRejectsCallbacksFromAnotherTask() async throws {
        let log = Ledger(url: file, recording: false)
        log.begin("old")
        log.beginRevision(1, submittedAt: Ledger.now)
        let old = log.queueRequest()
        log.log("intent_emitted", ["action_id": "a1"])
        XCTAssertTrue(log.recordedFiles().isEmpty)
        log.recording = true
        log.begin("new")
        log.beginRevision(1, submittedAt: Ledger.now)
        log.trace("model_end", ["status": "ok"], request: old)
        log.log("platform_accepted", ["action_id": "a1"])
        log.flush()
        let all = try rows(directory.appending(path: "ledger.v2.jsonl"))
        XCTAssertEqual(all.compactMap { $0["name"] as? String }, ["input_submitted"])
    }

    func testPlatformTraceIsScopedToExecutionAndSeparatesKeyUp() async throws {
        let log = Ledger(url: file)
        log.begin("task")
        log.beginRevision(1, submittedAt: Ledger.now)
        log.log("intent_emitted", ["action_id": "a"])
        log.dispatched("a", correlation: 7)
        let now = UInt64(Ledger.now)
        let p = ControlPermit(taskId:"task",instrRev:1,epoch:2,actionId:"a",corrId:7,payloadHash:"ok",
                              issuedAt:now,expiresAt:now+3000,anchor:nil)
        let gate = DeliveryGate()
        gate.arm("task",revision:1)
        let work = Delivery(gate:gate,permit:p) { _ in true }
        try await log.withDeliveryTrace("a") {
            try await work.run {
                let held = try Delivery.press(.key, down:{}, up:{})
                try Task.checkCancellation()
                await Task.yield()
                gate.freeze()
                held.release()
            }
        }
        XCTAssertThrowsError(try Delivery.post(.open) {})
        log.flush()
        let entries = try rows(directory.appending(path: "ledger.v2.jsonl"))
        XCTAssertEqual(entries.compactMap { $0["name"] as? String }.suffix(2), ["platform_submit", "platform_release"])
        XCTAssertEqual(entries.count, 5)
        let records = entries.suffix(2).compactMap { $0["data"] as? [String:Any] }
        XCTAssertEqual(records.compactMap { $0["part"] as? String }, ["down","up"])
        XCTAssertEqual(records.compactMap { $0["ordinal"] as? Int }, [1,2])
        XCTAssertEqual(records.last?["pair"] as? Int, 1)
        for record in records {
            let claim = try XCTUnwrap(record["claim_ms"] as? Double)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(record["submit_ms"] as? Double), claim)
        }
    }
}

extension LedgerTests {
    func testControlCutCanBeReplayedWithoutScreenContent() async throws {
        let log = Ledger(url:file)
        let gate = DeliveryGate()
        log.begin("cut")
        log.beginRevision(1,submittedAt:Ledger.now)
        gate.arm("cut", revision:1)
        let now = UInt64(Ledger.now)
        let p = ControlPermit(taskId:"cut",instrRev:1,epoch:2,actionId:"a",corrId:9,payloadHash:"secret",
                              issuedAt:now,expiresAt:now+5000,anchor:nil)
        log.log("intent_emitted",["action_id":"a"])
        log.dispatched("a",correlation:9)
        log.trace("control_claimed",["action_id":"a"])
        let work = Delivery(gate:gate,permit:p) { _ in true }
        try await log.withDeliveryTrace("a") {
            try await work.run {
                let held = try Delivery.press(.key, down:{}, up:{})
                let stop = gate.stop(input:Ledger.now)
                log.trace("stop_input",["source":"takeover","input_ms":stop.input,"physical":true])
                log.trace("control_frozen",["frozen_ms":stop.frozen])
                XCTAssertThrowsError(try held.more { XCTFail("unexpected key repeat") })
                held.release()
            }
        }
        log.log("platform_rejected",["action_id":"a","status":"uncertain"])
        log.log("task_report",["verified":[String](),"needs_review":["a"],"failed_or_unexecuted":[String]()])
        log.flush()
        let url = directory.appending(path:"ledger.v2.jsonl")
        XCTAssertFalse(try String(contentsOf:url,encoding:.utf8).contains("secret"))
        if let dest = ProcessInfo.processInfo.environment["FUYAO_TEST_CUT"] {
            try fm.copyItem(at:url,to:URL(filePath:dest))
        }
    }
}
