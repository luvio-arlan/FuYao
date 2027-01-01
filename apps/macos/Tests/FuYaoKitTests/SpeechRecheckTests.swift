import AVFoundation
import Speech
import XCTest
@testable import FuYaoKit

final class SpeechRecheckTests: XCTestCase {
    func testConfirmationNeedsANewFinalThatAgreesWithTheWholePreview() {
        XCTAssertTrue(SpeechRecheck.accepts("Where is the Send button?", preview: "where is the send button?"))
        XCTAssertTrue(SpeechRecheck.accepts("Stop now.", preview: "Stop now"))
        XCTAssertFalse(SpeechRecheck.accepts("...", preview: "..."))
        XCTAssertFalse(SpeechRecheck.accepts("Yes.", preview: "Yes?"))
        XCTAssertFalse(SpeechRecheck.accepts("Submit.", preview: "Do not submit."))
        XCTAssertFalse(SpeechRecheck.accepts("确认", preview: "确认吗"))
        XCTAssertFalse(SpeechRecheck.accepts("20", preview: "2.0"))
        XCTAssertFalse(SpeechRecheck.accepts("00 42", preview: "0042"))
    }

    func testPreRollIsBoundedAndAnOverlongSentenceCannotLoseItsPrefix() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        let packet = AnalyzerInput(buffer: buffer)
        var excerpt = SpeechExcerpt()
        for _ in 0..<800 { excerpt.append(packet, duration: 0.1, speaking: false) }
        XCTAssertTrue(excerpt.packets.isEmpty)
        excerpt.append(packet, duration: 0.1, speaking: true)
        XCTAssertEqual(excerpt.packets.count, 4)
        for _ in 0..<140 { excerpt.append(packet, duration: 0.1, speaking: true) }
        XCTAssertTrue(excerpt.packets.isEmpty)
        for _ in 0..<12 { excerpt.append(packet, duration: 0.1, speaking: false) }
        XCTAssertTrue(excerpt.packets.isEmpty)
    }
}
