import AVFoundation
import XCTest
@testable import FuYaoKit

/// Optional integration check. A local service produces WAV in memory, then
/// Apple's on-device recognizer reads a temporary file through the normal
/// dictation path. This never sends audio to a device or clicks anything.
@MainActor
final class LocalNarrationTests: XCTestCase {
    func testLoopbackNarrationThroughMacTranscriber() async throws {
        guard let url = ProcessInfo.processInfo.environment["FUYAO_TEST_VOICE"] else {
            throw XCTSkip("Set FUYAO_TEST_VOICE to a local speech URL. See Docs/ENGINEERING.md.")
        }
        var output = SpeechOutput()
        output.source = .local
        output.base = url
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let samples: [(AppLanguage, String)] = [(.chinese, "显示输入框。"), (.english, "Show fields.")]
        for (language, line) in samples {
            var data = Data()
            var timings = [Int]()
            for _ in 0..<3 {
                let start = Ledger.now
                data = try await output.renderLocal(line)
                timings.append(Int(Ledger.now - start))
                let audio = try AVAudioPlayer(data: data)
                XCTAssertEqual(audio.numberOfChannels, 1)
                XCTAssertGreaterThan(audio.duration, 0.35)
                XCTAssertLessThan(audio.duration, 5)
            }
            try data.write(to: file, options: .atomic)
            let speech = Dictation()
            var heard = [String]()
            speech.onFinal = { heard.append($0) }
            try await speech.play(file, hints: VoiceInput.terms(language), language: language)
            await speech.flush()
            print("TTS \(language) request_ms=\(timings) audio_bytes=\(data.count) local_transcript=\(heard)")
            XCTAssertEqual(heard.count, 1)
            let parsed = Skills.parse(VoiceInput.command(heard.first ?? ""), .init())
            XCTAssertEqual(parsed.commands, [.guide(.fields)])
        }
    }
}
