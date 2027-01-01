import AVFoundation
import XCTest
@testable import FuYaoKit

/// The Mac's input gain is often turned down. A quiet voice in a quiet room is
/// still a voice: no fixed loudness may decide whether someone is heard.
@MainActor
final class QuietSpeechTests: XCTestCase {
    static func scaled(_ source: URL, gain: Float, noise: Float, name: String) throws -> URL {
        let file = try AVAudioFile(forReading: source)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buf)
        let lead = AVAudioFrameCount(file.processingFormat.sampleRate)
        let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: buf.frameLength + lead)!
        out.frameLength = buf.frameLength + lead
        for c in 0..<Int(file.processingFormat.channelCount) {
            for i in 0..<Int(out.frameLength) {
                let voice = i < Int(lead) ? 0 : buf.floatChannelData![c][i - Int(lead)]
                out.floatChannelData![c][i] = voice * gain + Float.random(in: -1...1) * noise
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "quiet-\(name)-\(UUID().uuidString).caf")
        let writer = try AVAudioFile(forWriting: url, settings: file.processingFormat.settings)
        try writer.write(from: out)
        return url
    }

    private func hear(_ source: URL, gain: Float, noise: Float) async throws -> [String] {
        let url = try Self.scaled(source, gain: gain, noise: noise, name: "\(gain)")
        defer { try? FileManager.default.removeItem(at: url) }
        let speech = Dictation()
        var heard: [String] = []
        speech.onFinal = { heard.append($0) }
        if ProcessInfo.processInfo.environment["FUYAO_TRACE"] != nil { speech.inspectInput = { print("   ", $0) } }
        try await speech.play(url, hints: VoiceInput.terms(.chinese), language: .chinese)
        await speech.flush()
        print("QUIET gain=\(gain) noise=\(noise) heard=\(heard)")
        return heard
    }

    private func source() throws -> URL {
        guard let root = ProcessInfo.processInfo.environment["FUYAO_TEST_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh with the on-device voice installed.")
        }
        return URL(filePath: root).appending(path: "zh-where.aiff")
    }

    /// Recordings are paced in real time. Run the variants side by side.
    func testQuietVoicesAreHeardAndEmptyRoomsAreNot() async throws {
        let source = try source()
        let cases: [(Float, Float, Int)] = [(1, 0.0003, 1), (0.1, 0.0003, 1), (0.02, 0.0002, 1), (0.008, 0.0001, 1),
                                            (0.5, 0.01, 1), (0, 0.0003, 0), (0, 0.004, 0)]
        let runs = cases.map { c in Task { try await self.hear(source, gain: c.0, noise: c.1) } }
        for (run, c) in zip(runs, cases) {
            let heard = try await run.value
            XCTAssertEqual(heard.count, c.2, "gain \(c.0) noise \(c.1) \(heard)")
        }
    }

    func testLoudnessFollowsTheRoom() {
        for (room, voice) in [(0.0002, 0.0016), (0.001, 0.005), (0.01, 0.05)] as [(Float, Float)] {
            var ear = Loudness()
            for _ in 0..<20 { XCTAssertFalse(ear.hears(room, for: 0.1)) }
            XCTAssertFalse(ear.everRose)
            XCTAssertEqual(ear.meter(room), 0)
            XCTAssertTrue(ear.hears(voice, for: 0.1), "\(voice) over \(room)")
            XCTAssertGreaterThan(ear.meter(voice), 0.1)
        }
    }

    func testOneInventedWordIsNotSpeech() {
        XCTAssertFalse(SpeechRecheck.substantial("you"))
        XCTAssertFalse(SpeechRecheck.substantial("嗯。"))
        XCTAssertTrue(SpeechRecheck.substantial("打开音乐"))
        XCTAssertTrue(SpeechRecheck.substantial("open music"))
    }
}
