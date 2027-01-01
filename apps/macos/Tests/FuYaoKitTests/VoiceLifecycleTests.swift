import XCTest
@testable import FuYaoKit

@MainActor
final class VoiceLifecycleTests: XCTestCase {
    func testClosingDuringStartupCannotReopenInput() async throws {
        let e = TaskEngine(support: nil)
        var release: CheckedContinuation<Void, Never>?
        e.startInput = { _, _, _ in await withCheckedContinuation { release = $0 } }
        e.toggleMic()
        for _ in 0..<80 where release == nil { await Task.yield() }
        XCTAssertTrue(e.micStarting)
        XCTAssertTrue(e.micActive)
        XCTAssertFalse(e.micLive)
        e.toggleMic()
        XCTAssertFalse(e.micStarting)
        release?.resume()
        try await Task.sleep(for: .milliseconds(24))
        XCTAssertFalse(e.micActive)
        XCTAssertNil(e.notice)
    }

    func testOldFailureCannotEndNewSession() async throws {
        let e = TaskEngine(support: nil)
        var release: CheckedContinuation<Void, Never>?
        e.startInput = { _, _, _ in
            await withCheckedContinuation { release = $0 }
            throw Dictation.Failure.unavailable
        }
        e.toggleMic()
        for _ in 0..<80 where release == nil { await Task.yield() }
        e.reset()
        e.startInput = { _, _, _ in }
        e.toggleMic()
        release?.resume()
        try await Task.sleep(for: .milliseconds(24))
        XCTAssertTrue(e.micLive)
        XCTAssertNil(e.notice)
        e.muteMic()
        XCTAssertFalse(e.micActive)
    }

    func testVolatileSpeechCannotOpenAnAppOrBeginATurn() throws {
        let e = TaskEngine(support: nil)
        e.context.apps = [.init(id: "org.example.NoRealApp", names: ["星图"]), .init(id: "org.example.NoRealApp2", names: ["便笺"])]
        let tail = "打开星图和便笺"
        let p = try Skills.resolve(tail, e.context, previous: .auto)
        XCTAssertTrue(p.parsed.commands.contains(.openApp(id: "org.example.NoRealApp", name: "星图", settled: true)))
        e.hear(tail)
        XCTAssertTrue(e.hearing)
        XCTAssertEqual(e.transcript, tail)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertTrue(e.context.chosen.isEmpty)
        XCTAssertNil(e.taskId)
        e.hear(tail + "，不对，别开")
        e.muteMic()
        XCTAssertFalse(e.hearing)
        XCTAssertNil(e.preview)
        XCTAssertTrue(e.steps.isEmpty)
    }

    func testSpokenApprovalMustBeAnUnambiguousWholeSentence() {
        for text in ["确认的", "确，认", "发送了", "可以？", "y es", "ye s", "c o n f i r m", "yes?", "not yes", "ok then", "好的"] {
            XCTAssertNil(TaskEngine.verdict(text, spoken: true), text)
        }
        for text in ["确认。", "可以", "确认执行", "OK.", "Yes!", "Allow once."] {
            XCTAssertEqual(TaskEngine.verdict(text, spoken: true), true, text)
        }
        for text in ["不可以", "不要发。", "Don't send.", "Do not send", "Cancel", "拒绝"] {
            XCTAssertEqual(TaskEngine.verdict(text, spoken: true), false, text)
        }
    }

    func testSpeechCorrectionOnlyStandsDown() async throws {
        for phrase in ["听一下", "听一下。", "先听一下", "听一停", "停一下", "停一停"] {
            let t = try Skills.resolve(VoiceInput.command(phrase), .init(), previous: .guide)
            XCTAssertEqual(t.parsed.commands, [.stop])
        }
        for literal in ["输入听一下", "停下之后点提交", "只回答 听一下", "嗯", "好", "打开手机"] {
            XCTAssertEqual(VoiceInput.command(literal), literal)
        }
        let e = TaskEngine(support: nil)
        #if DEBUG || FUYAO_DEV
        e.poseVoice(0.5)
        #endif
        e.heard("听一下。")
        // 停的是手上的事，不是麦克风。
        XCTAssertTrue(e.micActive)
        XCTAssertTrue(e.current.isEmpty)
    }
}
