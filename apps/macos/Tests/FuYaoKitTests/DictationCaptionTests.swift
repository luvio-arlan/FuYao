import AppKit
import XCTest
@testable import FuYaoKit

final class DictationCaptionTests: XCTestCase {
    @MainActor func testVoiceWordsRemainWhole() {
        let line = "Open the first two invoices and check the order number."
        let s = DictationCaption.visible(line, width: 234)
        XCTAssertTrue(s.hasPrefix("…"))
        XCTAssertTrue(s.hasSuffix("check the order number."))
        XCTAssertTrue(line.contains(" " + s.dropFirst()))
        XCTAssertLessThanOrEqual((s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width, 234)
    }

    @MainActor func testNoMutationForShortTextOrContinuousRun() {
        for short in ["Open Mail", "帮我打个电话", "сделай фото", "📄 资料", "رقم الطلب"] {
            XCTAssertEqual(DictationCaption.visible(short, width: 234), short)
        }
        let cjk = "帮我把今天的工作总结放进昨天的登记表中"
        XCTAssertEqual(DictationCaption.visible(cjk, width: 180), cjk)
    }

    @MainActor func testLongRevisionsPreserveGraphemesAndLastWord() {
        let prefix = String(repeating: "hello 👩🏻‍💻 e\u{301} ", count: 1000)
        let s = DictationCaption.visible(prefix + "order 2026-Q4", width: 148)
        XCTAssertTrue(s.hasSuffix("order 2026-Q4"))
        XCTAssertTrue(s.hasPrefix("…"))
        XCTAssertLessThan(s.count, 96)
        let cjk = DictationCaption.visible(String(repeating: "甲", count: 110) + "👨‍👩‍👦", width: 160)
        XCTAssertTrue(cjk.first == "…" && cjk.last == "👨‍👩‍👦")
        XCTAssertLessThanOrEqual(cjk.count, 97)
    }
}
