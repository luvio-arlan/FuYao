import XCTest
@testable import FuYaoKit

final class SpeechBoundaryTests: XCTestCase {
    func testLateTranscriptsCannotConfirmSomethingTheyPredate() {
        var gate = SpeechBoundary()
        XCTAssertEqual(gate.lane(start: 0, end: 0.7), .command)
        gate.newQuestion(at: 0.8)
        XCTAssertEqual(gate.lane(start: 0.25, end: 0.75), .ignore)
        XCTAssertEqual(gate.lane(start: 0.75, end: 1.8), .ignore)
        XCTAssertEqual(gate.lane(start: 1.10, end: 1.9), .command)
        gate.newQuestion(at: 2.0)
        XCTAssertEqual(gate.lane(start: 1.10, end: 1.9), .ignore)
        XCTAssertEqual(gate.lane(start: .nan, end: 2), .ignore)
        XCTAssertEqual(gate.lane(start: 3, end: 2), .ignore)
    }

    func testDuringAndAcrossPlaybackOnlyStopCanGetThrough() {
        var gate = SpeechBoundary()
        gate.playback(true, at: 0.9)
        XCTAssertEqual(gate.lane(start: 0.2, end: 0.65), .ignore)
        XCTAssertEqual(gate.lane(start: 1.0, end: 1.5), .stopOnly)
        gate.newQuestion(at: 1.65)
        XCTAssertEqual(gate.lane(start: 1.7, end: 1.8), .stopOnly)
        gate.playback(false, at: 2.0)
        XCTAssertEqual(gate.lane(start: 1.1, end: 1.8), .stopOnly)
        XCTAssertEqual(gate.lane(start: 1.8, end: 2.9), .stopOnly)
        XCTAssertEqual(gate.lane(start: 2.1, end: 2.6), .stopOnly)
        XCTAssertEqual(gate.lane(start: 2.39, end: 3.1), .command)
        gate.playback(true, at: 3.3)
        gate.playback(false, at: 4.0)
        XCTAssertEqual(gate.lane(start: 1.8, end: 2.9), .ignore)
        XCTAssertEqual(gate.lane(start: 3.9, end: 4.3), .stopOnly)
        XCTAssertEqual(gate.lane(start: 4.5, end: 4.7), .command)
    }

    func testStopOnlyVocabularyNeverAnswersOrExecutes() {
        for t in ["停", "停一下。", "听一下", "先停一下", "停止", "取消", "Stop!", "STOP NOW", "Cancel.", "please stop."] {
            XCTAssertTrue(VoiceInput.interrupt(t), t)
        }
        for t in ["确认", "可以。", "确认执行", "发送", "打开邮箱", "请点击停止按钮", "不停", "Allow once", "Yes!", "Press Stop", "nonstop", "Don’t stop"] {
            XCTAssertFalse(VoiceInput.interrupt(t), t)
        }
    }
}
