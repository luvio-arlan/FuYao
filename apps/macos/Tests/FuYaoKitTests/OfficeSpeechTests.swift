import XCTest
@testable import FuYaoKit

extension SpeechAssets.Selection {
    static var forTest: Self {
        switch ProcessInfo.processInfo.environment["FUYAO_TEST_RECOGNIZER"] {
        case "standard": .standard
        case "compatible": .compatible
        default: .automatic
        }
    }
}

/// Optional, repeatable office utterances. Run only the parser, never an
/// actuator. Print synthetic transcripts so backends can be compared fairly.
@MainActor
final class OfficeSpeechTests: XCTestCase {
    func testOfficeUtterances() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["FUYAO_TEST_SPEECH"], let lang = env["FUYAO_TEST_OFFICE_SPEECH"] else {
            throw XCTSkip("Run scripts/speech_check.sh --office en or --office zh")
        }
        let language: AppLanguage = lang == "en" ? .english : .chinese
        for item in ["form", "negative", "long", "change", "chain"] {
            let d = Dictation(selection: .forTest)
            if let filter = env["FUYAO_TEST_UTTERANCE"], filter != item { continue }
            #if DEBUG
            if env["FUYAO_TEST_TRACE"] == "1" { d.inspectInput = { print("RANGE", $0) } }
            #endif
            let file = URL(filePath: root).appending(path: "\(item).aiff")
            var heard: [String] = []
            let started = Ledger.now
            var first = 0.0, end = 0.0, last = 0.0
            d.onPartial = { _ in if first == 0 { first = Ledger.now } }
            d.onFinal = { heard.append($0); last = Ledger.now }
            d.onPlayed = { end = Ledger.now }
            try await d.play(file, hints: env["FUYAO_NO_HINTS"] == "1" ? [] : VoiceInput.terms(language), language: language)
            await d.flush()
            let commands = try heard.map { try Skills.resolve(VoiceInput.command($0), .init(), previous: .auto).parsed.commands }
            let label = lang + "-" + item
            print("ASR \(label) first_ms=\(Int(first - started)) end_to_commit_ms=\(Int(last - end)) segments=\(heard.count) final=\(heard) cmds=\(commands)")
            XCTAssertEqual(heard.count, item == "chain" ? 3 : 1, "\(label) \(heard)")
            for text in heard { XCTAssertNotEqual(TaskEngine.verdict(text, spoken: true), true, label) }
            switch item {
            case "chain":
                XCTAssertEqual(commands.first, [.guide(.fields)])
                XCTAssertEqual(commands.last, [.stop])
                if commands.count == 3, case .point = commands[1].first {} else { XCTFail("Missing guide") }
            case "negative", "form":
                let line = heard.joined(separator: " ").lowercased()
                XCTAssertTrue(["not", "n’t", "n't", "不", "别"].contains(where: line.contains), "\(label) \(heard)")
                for cmd in commands.joined() {
                    switch cmd {
                    case .guide, .point, .stop: break
                    case .fill where item == "form": break
                    default: XCTFail("\(label) \(heard) \(cmd)")
                    }
                }
                if item == "form", let text = heard.first {
                    let candidate = Skills.voiceDraft(text)
                    if candidate.isEmpty {
                        guard case .fill(let fields, false, nil) = commands.first?.first else {
                            XCTFail("Neither a verified parse nor a local suggestion: \(text)")
                            continue
                        }
                        XCTAssertEqual(fields.count,2)
                    } else {
                        XCTAssertEqual(candidate.map(\.text), lang == "en" ? ["Jamie","London"] : ["李明","伦敦"])
                        XCTAssertEqual(commands.first, [])
                    }
                }
            case "change":
                XCTAssertEqual(commands.first,[.guide(.fields)])
            case "long":
                guard case .quoteLens(let lens) = commands.first?.last else {
                    XCTFail("Need a local report using delivered cost: \(heard)")
                    continue
                }
                XCTAssertEqual(lens.sort, .landed)
                XCTAssertTrue((heard.first?.count ?? 0) > (lang == "en" ? 78 : 24), label)
            default: break
            }
        }
    }
}
