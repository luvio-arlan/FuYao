import XCTest
@testable import FuYaoKit

@MainActor
final class LocalCalculationTests: XCTestCase {
    func testSpokenAndTypedArithmeticNeverStartsAModelOrChangesAScreen() {
        let engine = TaskEngine(support: nil)
        engine.voice.muted = true
        defer { engine.reset() }
        for (question, expected) in [
            ("25 分钟后是 14:10，现在是几点？请使用 24 小时制。","13:45"),
            ("1/3 + 0.3","19/30"),
            ("30 minutes after 23:50","00:20"),
            ("十二乘以三","36"),
        ] {
            for source in ["voice","keyboard"] {
                engine.submit(question, source: source)
                XCTAssertEqual(engine.answer?.text, expected)
                XCTAssertEqual(engine.answer?.outcome, .done)
                XCTAssertEqual(engine.interaction, .ask)
                XCTAssertEqual(engine.route, .local)
                XCTAssertEqual(engine.egressBytes, 0)
                XCTAssertNil(engine.consent)
                XCTAssertTrue(engine.steps.isEmpty)
                XCTAssertFalse(engine.busy)
                XCTAssertFalse(engine.ledger.events.contains { ["model_request","screen_read"].contains($0.name) })
            }
        }
    }

    func testQuestionIsNotAppliedToDictationOrWebSearch() throws {
        for text in ["输入「1+1」", "Search the web for 1+1", "把 1+1 填到单元格", "25 分钟后提醒我"] {
            XCTAssertNil(try Skills.resolve(text, ParseContext(), previous:.ask).answer, text)
        }
    }
}
