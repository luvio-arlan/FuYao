import CryptoKit
import XCTest
@testable import FuYaoKit

@MainActor
final class OnDevicePackTests: XCTestCase {
    func testPinnedSourceAndTransport() throws {
        let asset = LocalWeights.qwen(in: .temporaryDirectory)
        XCTAssertEqual(asset.bytes, 3_032_091_584)
        XCTAssertEqual(asset.sha256.count, 64)
        XCTAssertEqual(LocalWeights.download.lastPathComponent, asset.url.lastPathComponent)
        XCTAssertTrue(ModelDownload.allowed(LocalWeights.download))
        XCTAssertTrue(ModelDownload.allowed(URL(string: "https://cas-bridge.xethub.hf.co/signed")!))
        for host in ["http://huggingface.co/a", "https://bad-hf.co/m", "https://hf.co.evil.invalid/a",
                     "https://user@hf.co/a", "https://localhost/a", "file:///tmp/model", "https://hf.co:444/a"] {
            XCTAssertFalse(ModelDownload.allowed(try XCTUnwrap(URL(string: host))))
        }
    }

    func testPinnedDownloadUsingPublicModelCard() async throws {
        guard ProcessInfo.processInfo.environment["FUYAO_TEST_MODEL_DOWNLOAD"] == "1" else {
            throw XCTSkip("Optional HTTPS smoke test. Fetches the 432-byte public model card only.")
        }
        let url = LocalWeights.download.deletingLastPathComponent().appending(path: "README.md")
        let tmp = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            for try await _ in try ModelDownload.receive(url, at: tmp, expecting: 433) {}
            XCTFail("Accepted an unexpected asset size")
        } catch LocalIssue.weights {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))
        var progress: Int64 = 0
        for try await bytes in try ModelDownload.receive(url, at: tmp, expecting: 432) {
            XCTAssertGreaterThanOrEqual(bytes, progress)
            progress = bytes
        }
        let data = try Data(contentsOf: tmp)
        XCTAssertEqual(data.count, 432)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("Qwen"))
    }

    func testVoiceCanCheckTheModelAndSwitchOfflineWithoutUsingAService() async throws {
        let e = TaskEngine(support: nil)
        e.voice.muted = true
        defer { e.reset() }
        var p = try XCTUnwrap(e.models.list.first { $0.id == "openai" })
        p.added = true
        e.models.put(p)
        e.submit("What model am I using?", source: "voice")
        XCTAssertTrue(e.notice?.text.contains(p.short) == true)
        XCTAssertFalse(e.busy)
        XCTAssertEqual(e.models.active?.id, p.id)
        e.submit("切换到本机模型", source: "voice")
        XCTAssertNil(e.models.active, "An absent local component must never fall through to a hosted account")
        XCTAssertEqual(e.notice?.needsModel, true)
        e.models.use(p.id)
        e.submit("Use local commands only", source: "voice")
        XCTAssertNil(e.models.active)
        XCTAssertEqual(e.notice?.needsModel, false)
        XCTAssertFalse(e.busy)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertNil(e.consent)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
    }

    func testOfflineInstallIsAtomicAndPreservesTheOriginal() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let original = folder.appending(path: "original.gguf")
        let broken = folder.appending(path: "bad.gguf")
        let good = Data("Sample contents".utf8)
        let bad = Data("Broken contents".utf8)
        XCTAssertEqual(good.count, bad.count)
        try good.write(to: original)
        try bad.write(to: broken)
        let hash = SHA256.hash(data: good).map { String(format: "%02x", $0) }.joined()
        let managed = folder.appending(path: "Models/test.gguf")
        let weights = LocalWeights(url: managed, bytes: Int64(good.count), sha256: hash)
        let store = ModelStore(support: nil)
        store.runner = LocalRunner(executable: URL(filePath: "/usr/bin/false"), weights: weights)
        let pack = OnDevicePack(weights: weights)
        store.onDevicePack = pack
        XCTAssertFalse(pack.installed)
        pack.install(from: broken, into: store)
        for _ in 0..<200 where pack.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = pack.stage else { return XCTFail("Corrupt file accepted") }
        XCTAssertFalse(fm.fileExists(atPath: managed.path))
        XCTAssertNil(store.active)
        pack.install(from: original, into: store)
        for _ in 0..<200 where pack.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(pack.installed)
        XCTAssertEqual(store.active?.id, ModelProfile.native.id)
        store.goOffline()
        XCTAssertFalse(store.localCommand(.useLocalModel).needsSetup)
        XCTAssertEqual(store.active?.id, ModelProfile.native.id)
        XCTAssertEqual(try Data(contentsOf: original), good)
        XCTAssertEqual(try Data(contentsOf: managed), good)
        pack.install(from: broken, into: store)
        for _ in 0..<200 where pack.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = pack.stage else { return XCTFail("Corrupt replacement accepted") }
        XCTAssertEqual(try Data(contentsOf: managed), good)
        pack.install(from: broken, into: store)
        pack.cancel()
        XCTAssertEqual(pack.stage, .idle)
        XCTAssertEqual(try Data(contentsOf: managed), good)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: managed.deletingLastPathComponent().path), ["test.gguf"])
    }
}
