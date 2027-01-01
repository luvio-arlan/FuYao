import CryptoKit
import XCTest
@testable import FuYaoKit

@MainActor
final class LocalRunnerTests: XCTestCase {
    private func fixture(idle: Duration = .seconds(15), timeout: Duration = .seconds(4)) throws -> LocalRunner {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let program = dir.appending(path: "test-runner")
        // This process cannot read a real screen, model file or credential.
        try #"""
        #!/usr/bin/python3 -I
        import os, struct, sys, time
        def emit(kind, data=b""):
            for byte in struct.pack(">cI", kind, len(data)) + data:
                os.write(1, bytes([byte]))
        emit(b"H", b"FY01")
        while True:
            header = sys.stdin.buffer.read(5)
            if not header: break
            kind, n = struct.unpack(">cI", header)
            assert kind == b"Q"
            body = sys.stdin.buffer.read(n)
            if body == b"stop": break
            if body == b"large":
                os.write(1, struct.pack(">cI", b"S", 0xffffffff))
                continue
            if body == b"bad":
                emit(b"E")
                continue
            if body == b"half":
                os.write(1, b"S\0\0\0")
                break
            emit(b"S", b"200")
            if body == b"stall":
                time.sleep(30)
            emit(b"D", body)
            emit(b"E")
        """#.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        let url = dir.appending(path: "fixture.gguf")
        let data = Data("Test file".utf8)
        try data.write(to: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let weights = LocalWeights(url: url, bytes: Int64(data.count), sha256: digest)
        return LocalRunner(executable: program, weights: weights, idle: idle, timeout: timeout)
    }

    private func send(_ body: String, to runner: LocalRunner) async throws -> String {
        var result = Data(), status = 0
        for try await piece in runner.stream(Data(body.utf8)) {
            switch piece {
            case .status(let code): status = code
            case .data(let data): result.append(data)
            }
        }
        try Task.checkCancellation()
        XCTAssertEqual(status, 200)
        return String(decoding: result, as: UTF8.self)
    }

    func testFragmentedFramesAreReassembledAndWorkerSleeps() async throws {
        let r = try fixture(idle: .milliseconds(110))
        defer { r.reset() }
        let a = try await send("你\n好 🐋", to: r)
        let b = try await send("Two", to: r)
        XCTAssertEqual(a, "你\n好 🐋")
        XCTAssertEqual(b, "Two")
        XCTAssertEqual(r.launches, 1)
        XCTAssertTrue(r.isLoaded)
        for _ in 0..<100 where r.isLoaded { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(r.isLoaded)
        _ = try await send("Again", to: r)
        XCTAssertEqual(r.launches, 2)
    }

    func testSynchronousResetInvalidatesAnEnqueuedRequest() async throws {
        let runner = try fixture()
        defer { runner.reset() }
        let stream = runner.stream(Data("queued".utf8))
        runner.reset()
        do {
            for try await _ in stream { XCTFail("A discarded turn cannot produce events") }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(runner.launches, 0)
        XCTAssertFalse(runner.isLoaded)
        let next = try await send("new", to: runner)
        XCTAssertEqual(next, "new")
        XCTAssertEqual(runner.launches, 1)
    }

    func testCancelledConsumerCannotPoisonTheNextExchange() async throws {
        let r = try fixture()
        defer { r.reset() }
        let first = Task { try await self.send("stall", to: r) }
        for _ in 0..<120 where !r.isLoaded { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(r.isLoaded)
        try await Task.sleep(for: .milliseconds(130))
        first.cancel()
        do { _ = try await first.value; XCTFail("A cancelled request cannot succeed") }
        catch is CancellationError {}
        let reply = try await send("New request", to: r)
        XCTAssertEqual(reply, "New request")
        XCTAssertEqual(r.launches, 2)
    }

    func testBrokenPipesMalformedFramesAndSizeLimitsFailClosed() async throws {
        let r = try fixture()
        defer { r.reset() }
        for bad in ["bad", "large", "half", "stop", "", String(repeating: "a", count: 2_097_153)] {
            do { _ = try await send(bad, to: r); XCTFail("Accepted damaged frame") }
            catch is LocalIssue {}
            XCTAssertFalse(r.isLoaded)
        }
        XCTAssertEqual(r.launches, 4)
    }

    func testStalledRunnerHasAFiniteDeadline() async throws {
        let r = try fixture(timeout: .milliseconds(500))
        defer { r.reset() }
        do { _ = try await send("stall", to: r); XCTFail("Missing timeout") }
        catch LocalIssue.timeout {}
        XCTAssertFalse(r.isLoaded)
    }

    func testReplacedWeightsOfTheSameSizeInvalidateTheWarmModel() async throws {
        let r = try fixture()
        defer { r.reset() }
        _ = try await send("First", to: r)
        try Data("New file!".utf8).write(to: r.weights.url, options: .atomic)
        do { _ = try await send("Second", to: r); XCTFail("Used unchecked weights") }
        catch LocalIssue.weights {}
        XCTAssertFalse(r.isLoaded)
        XCTAssertEqual(r.launches, 1)
        let link = r.weights.url.deletingLastPathComponent().appending(path: "link.gguf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: r.weights.url)
        XCTAssertNil(LocalWeights(url: link, bytes: 9, sha256: "irrelevant").identity)
    }
}
