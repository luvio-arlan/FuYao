import AVFoundation
import Speech
import XCTest
@testable import FuYaoKit

@MainActor
final class ListeningTests: XCTestCase {
    private func ready() async -> TaskEngine {
        Prefs.shared.standby = true
        let e = TaskEngine(support: nil)
        e.startInput = { _, _, _ in }
        e.loud = { false }
        e.toggleMic()
        for _ in 0..<80 where !e.micLive { await Task.yield() }
        return e
    }

    func testOnlyTheNameAtTheStartCalls() {
        for (said, rest) in [("扶摇，打开备忘录", "打开备忘录"), ("扶摇", ""), ("嘿扶摇 停一下", "停一下"), ("浮瑶帮我放首歌", "帮我放首歌"),
                             ("服药。", ""), ("Hey FuYao, open Notes", "open Notes"), ("fu yao", "")] {
            XCTAssertEqual(WakeName.after(said), rest, said)
        }
        for said in ["打开扶摇的设置", "服药时间到了", "你好", "夫妻", "fuyaos are", "我昨天用扶摇", ""] { XCTAssertNil(WakeName.after(said), said) }
    }

    func testStandbyIgnoresTalkUntilCalled() async {
        let e = await ready()
        e.rest()
        XCTAssertTrue(e.standing)
        XCTAssertFalse(e.micActive)
        var woke = 0
        e.onWake = { woke += 1 }
        e.hear("今天晚上吃什么")
        e.heard("今天晚上吃什么")
        XCTAssertFalse(e.hearing)
        XCTAssertEqual(e.turn, 0)
        XCTAssertEqual(woke, 0)
        e.hear("扶摇")
        XCTAssertTrue(e.micActive)
        XCTAssertEqual(woke, 1)
        XCTAssertFalse(e.hearing)
        e.hear("扶摇，八乘")
        XCTAssertEqual(e.transcript, "八乘")
        e.heard("扶摇，八乘九等于多少")
        XCTAssertEqual(e.answer?.text.contains("72"), true)
        XCTAssertTrue(e.micActive)
        e.muteMic()
    }

    func testStoppingATaskKeepsListening() async {
        let e = await ready()
        e.heard("停一下")
        XCTAssertTrue(e.micActive)
        e.reset()
        XCTAssertTrue(e.micActive)
        e.toggleMic()
        XCTAssertFalse(e.micLive)
        XCTAssertFalse(e.standing)
    }

    func testMusicOnTheSpeakersNeedsTheName() {
        var a = Attention()
        a.open(loud: false, now: 0)
        XCTAssertNil(a.hear("窗外的麻雀", standby: false, asked: false, busy: false, now: 3000) { true })
        XCTAssertEqual(a.hear("停一下", standby: false, asked: false, busy: true, now: 3100) { true }, "停一下")
        XCTAssertEqual(a.hear("可以", standby: false, asked: true, busy: false, now: 3200) { true }, "可以")
        a.finish()
        XCTAssertEqual(a.hear("扶摇换一首", standby: false, asked: false, busy: false, now: 4000) { true }, "换一首")
        a.finish()
        XCTAssertEqual(a.hear("声音小一点", standby: false, asked: false, busy: false, now: 9000) { true }, "声音小一点")
        a.finish()
        XCTAssertNil(a.hear("在电线杆上多嘴", standby: false, asked: false, busy: false, now: 30000) { true })
    }

    func testAMisheardSentenceListensAgain() async throws {
        let e = await ready()
        e.hear("帮我")
        e.recoverMic(Dictation.Failure.unclear)
        XCTAssertFalse(e.micLive)
        for _ in 0..<80 where !e.micLive { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(e.micActive)
        XCTAssertNotNil(e.notice)
        for _ in 0..<5 { e.recoverMic(Dictation.Failure.unclear) }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(e.micLive)
    }

    func testDozingHoldsSilenceAndKeepsTheFirstSyllable() throws {
        let t = InputTimeline()
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
        _ = stream
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        func send(_ level: Float) -> InputTimeline.Result {
            let r = t.deliver(AnalyzerInput(buffer: buffer), level: level, duration: 0.1, to: feed)
            _ = t.takeSamples()
            return r
        }
        t.doze(true)
        for _ in 0..<60 { _ = send(0.0005) }
        XCTAssertEqual(t.seconds, 2.5, accuracy: 0.15)
        let before = t.seconds
        XCTAssertEqual(send(0.08), .accepted)
        XCTAssertEqual(t.seconds - before, 0.7, accuracy: 0.11)
        t.doze(false)
        XCTAssertEqual(send(0.0005), .accepted)
    }
}
