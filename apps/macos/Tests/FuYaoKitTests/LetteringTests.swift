import XCTest
@testable import FuYaoKit

final class LetteringTests: XCTestCase {
    func testShorterIsLarger() {
        let lines = ["好的", "播放周杰伦的晴天", String(repeating: "字", count: 28), String(repeating: "字", count: 60), String(repeating: "字", count: 200)]
        let sizes = lines.map { Lettering.size($0, settled: true) }
        XCTAssertEqual(sizes, sizes.sorted(by: >))
        XCTAssertGreaterThanOrEqual(sizes[0], 70)
        XCTAssertGreaterThanOrEqual(sizes[4], 22)
        XCTAssertLessThanOrEqual(Lettering.size("好", settled: false), 66)
    }

    func testWrappedLinesAreBalanced() {
        let t = String(repeating: "字", count: 28), size = Lettering.size(t, settled: true)
        let w = Lettering.column(t, size: size, widest: 1040)
        XCTAssertLessThan(w, 1040)
        XCTAssertGreaterThan(w * 2, 28 * size)
        XCTAssertEqual(Lettering.broken("明天上海多云转小雨，最高 11 度，出门带把伞，傍晚风会大一些。", size: 52, widest: 1040), "明天上海多云转小雨，最高 11 度，\n出门带把伞，傍晚风会大一些。")
        XCTAssertEqual(Lettering.column("好的", size: 84, widest: 1040), 1040)
    }

    func testListsAreWrittenButTablesAndCodeStayInThePanel() {
        XCTAssertTrue(Lettering.fits("今天三件事\n- **买菜**\n- 开会\n- 跑步"))
        XCTAssertEqual(Lettering.plain("## 今天\n- **买菜**"), "今天\n· 买菜")
        for t in ["```\nlet a = 1\n```", "| a | b |\n|--|--|", String(repeating: "长", count: 300), "看 [这里](https://a.b)"] { XCTAssertFalse(Lettering.fits(t), t) }
        XCTAssertTrue(Lettering.tail(String(repeating: "说", count: 200)).hasPrefix("…"))
        XCTAssertEqual(Lettering.tail("短"), "短")
    }
}
