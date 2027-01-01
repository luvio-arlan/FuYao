import XCTest
@testable import FuYaoKit

/// Optional on-device benchmark. The input is synthesized speech in files.
/// It never subscribes to the microphone, plays speakers or dispatches clicks.
@MainActor
final class SpokenCommandTests: XCTestCase {
    private var compatibility: String? { ProcessInfo.processInfo.environment["FUYAO_TEST_LOCALE"] }
    private var languages: [String] { compatibility.map { [$0] } ?? ["en", "zh"] }
    private func makeSpeech() -> Dictation { Dictation(selection: .forTest) }

    func testFilesThroughLocalTranscriberAndTurnResolver() async throws {
        guard let root = ProcessInfo.processInfo.environment["FUYAO_TEST_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh with both on-device voices installed.")
        }
        let types = ["fields", "where", "stop", "read", "resume", "copy", "model"]
        for lang in languages {
            let language = lang == "en" ? AppLanguage.english : .chinese
            for kind in types + (lang == "zh" ? ["readback"] : []) {
                let file = URL(filePath: root).appending(path: "\(lang)-\(kind).aiff")
                let speech = makeSpeech()
                var heard: [String] = []
                var partials: [String] = []
                let started = Ledger.now
                var first = 0.0, end = 0.0, last = 0.0
                speech.onPartial = {
                    partials.append($0)
                    if first == 0 { first = Ledger.now }
                }
                speech.onFinal = { heard.append($0); last = Ledger.now }
                speech.onPlayed = { end = Ledger.now }
                try await speech.play(file, hints: VoiceInput.terms(language), language: language)
                await speech.flush()
                let label = lang + "-" + kind
                print("ASR \(label) first_ms=\(Int(first - started)) end_to_commit_ms=\(Int(last - end)) segments=\(heard.count) final=\(heard)")
                XCTAssertEqual(heard.count, 1, "\(label) \(partials)")
                guard let text = heard.first else { continue }
                let t = try Skills.resolve(VoiceInput.command(text), .init(), previous: .auto)
                switch kind {
                case "where":
                    XCTAssertEqual(t.scope, .guide, "\(label) \(text)")
                    guard case .point = t.parsed.commands.first else { XCTFail("No anchor \(text)"); continue }
                case "fields":
                    XCTAssertEqual(t.parsed.commands, [.guide(.fields)], label)
                case "read", "readback":
                    XCTAssertEqual(t.parsed.commands, [.guide(.readAnswer)], label)
                case "resume":
                    XCTAssertEqual(t.parsed.commands, [.guide(.continueReading)], label)
                case "copy":
                    XCTAssertEqual(t.parsed.commands, [.guide(.copyAnswer)], label)
                case "model":
                    XCTAssertEqual(t.parsed.commands, [.guide(.useLocalModel)], label)
                default:
                    XCTAssertEqual(t.parsed.commands, [.stop], label)
                }
            }
        }
    }

    func testPlaybackOnlyAllowsInterruptionEvenWithDelayedResults() async throws {
        guard let root = ProcessInfo.processInfo.environment["FUYAO_TEST_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh to test playback isolation.")
        }
        let base = URL(filePath: root)
        for lang in languages {
            let language = lang == "en" ? AppLanguage.english : .chinese
            for kind in ["stop","approve","fields"] {
                let file = base.appending(path: "\(lang)-\(kind).aiff")
                let speech = makeSpeech()
                var interrupted = 0, emitted = 0
                var finish = 0.0, didStop = 0.0
                speech.onPartial = { _ in emitted += 1 }
                speech.onFinal = { _ in emitted += 1 }
                speech.onInterrupt = { interrupted += 1; didStop = Ledger.now }
                speech.onPlayed = { [weak speech] in
                    finish = Ledger.now
                    speech?.playback(false)
                }
                speech.playback(true)
                try await speech.play(file, hints: VoiceInput.terms(language), language: language)
                await speech.flush()
                print("ASR \(lang)-overlap-\(kind) interrupts=\(interrupted) emitted=\(emitted) delay_ms=\(didStop > 0 ? Int(didStop - finish) : 0)")
                XCTAssertEqual(emitted, 0, "\(lang) \(kind)")
                XCTAssertEqual(interrupted, kind == "stop" ? 1 : 0, "\(lang) \(kind)")
            }
        }
    }

    func testLateResultsCannotAnswerANewQuestion() async throws {
        guard let root = ProcessInfo.processInfo.environment["FUYAO_TEST_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh to test timing of spoken confirmations.")
        }
        for lang in languages {
            let file = URL(filePath: root).appending(path: "\(lang)-approve.aiff")
            let language = lang == "en" ? AppLanguage.english : .chinese
            let speech = makeSpeech()
            var heard: [String] = []
            speech.onFinal = { heard.append($0) }
            speech.onPlayed = { [weak speech] in speech?.newQuestion() }
            try await speech.play(file, hints: VoiceInput.terms(language), language: language, pause: 1.1)
            await speech.flush()
            XCTAssertTrue(heard.isEmpty, "\(lang) \(heard)")
        }
    }

    func testDictationResumesAfterPlaybackWithoutCarryingAcrossItsWords() async throws {
        guard let root = ProcessInfo.processInfo.environment["FUYAO_TEST_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh to test the transition back to listening.")
        }
        for lang in languages {
            let file = URL(filePath: root).appending(path: "\(lang)-handoff.aiff")
            let language = lang == "en" ? AppLanguage.english : .chinese
            let speech = makeSpeech()
            var heard: [String] = []
            var partials: [String] = []
            speech.onFinal = { heard.append($0) }
            speech.onPartial = { partials.append($0) }
            speech.playback(true)
            let job = Task { try await speech.play(file, hints: VoiceInput.terms(language), language: language) }
            defer { job.cancel() }
            for _ in 0..<500 where !speech.live { try await Task.sleep(for: .milliseconds(10)) }
            // Both fixtures contain a deliberately silent separator here.
            try await Task.sleep(for: .milliseconds(1300))
            speech.playback(false)
            try await job.value
            await speech.flush()
            print("ASR \(lang)-handoff \(heard)")
            XCTAssertTrue(partials.allSatisfy { !$0.contains("确认") && !$0.lowercased().contains("confirm") })
            XCTAssertEqual(heard.count, 1)
            XCTAssertEqual(Skills.parse(heard.first ?? "",.init()).commands, [.guide(.fields)])
        }
    }

    func testCancelledReaderCannotContributeToNextUtterance() async throws {
        guard let root = ProcessInfo.processInfo.environment["FUYAO_TEST_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh to test voice cancellation.")
        }
        let speech = makeSpeech(), base = URL(filePath: root)
        var heard: [String] = []
        speech.onFinal = { heard.append($0) }
        let first = compatibility ?? "zh"
        let second = compatibility ?? "en"
        let old = Task { try await speech.play(base.appending(path: "\(first)-where.aiff"), hints: [], language: first == "zh" ? .chinese : .english) }
        for _ in 0..<500 where !speech.live { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(320))
        speech.stop(keep: false)
        _ = try? await old.value
        XCTAssertFalse(speech.live)
        try await speech.play(base.appending(path: "\(second)-fields.aiff"), hints: [], language: second == "zh" ? .chinese : .english)
        await speech.flush()
        XCTAssertEqual(heard.count, 1)
        XCTAssertEqual(Skills.parse(heard.first ?? "",.init()).commands, [.guide(.fields)])
    }
}
