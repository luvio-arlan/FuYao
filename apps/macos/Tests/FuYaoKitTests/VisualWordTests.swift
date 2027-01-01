import XCTest
@testable import FuYaoKit

final class VisualWordTests: XCTestCase {
    private let window = CGRect(x: -1024, y: -430, width: 840, height: 630)
    private let box = CGRect(x: -900, y: -310, width: 80, height: 20)
    private var point: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    private func word(_ text: String = "保存草稿", dx: Double = 0,
                      id: UInt32 = 8, confidence: Float = 1) -> VisualWord {
        VisualWord(text: text, rect: box.offsetBy(dx: dx, dy: 0), id: id, confidence: confidence)
    }

    func testOnlyTheOriginalCenterWithOneLocalWitness() {
        let original = word()
        for drift in [-3.0, -0.5, 0, 1, 3] {
            let local = word(dx: drift, confidence: 0.5)
            let far = word(dx: 200)
            XCTAssertTrue(original.present(at: point, among: [local, far], window: 8, bounds: window, masks: []))
        }
        let bad: [[VisualWord]] = [
            [], [word(dx: 190)], [word(id: 22)], [word("保存草图")], [original, original],
            [original, word("发送", dx: 1)], [word(dx: 4)], [word(id: 0)], [word(dx: 22)],
            [word(confidence: 0.3)], [word(confidence: .nan)]
        ]
        for words in bad {
            XCTAssertFalse(original.present(at: point, among: words, window: 8, bounds: window, masks: []))
        }
    }

    func testAWordCannotAuthorizeAnArbitraryNeighborOrHiddenPixels() {
        let original = word()
        for p in [CGPoint(x: box.minX - 1, y: box.midY), .zero,
                  CGPoint(x: CGFloat.nan, y: point.y), CGPoint(x: point.x, y: point.y + 9.9)] {
            XCTAssertFalse(original.present(at: p, among: [original], window: 8, bounds: window, masks: []))
        }
        for mask in [box, box.offsetBy(dx: 75, dy: 0), .infinite, .null] {
            XCTAssertFalse(original.present(at: point, among: [original], window: 8, bounds: window, masks: [mask]))
        }
        XCTAssertFalse(original.present(at: point, among: [original], window: 77, bounds: window, masks: []))
        XCTAssertFalse(original.present(at: point, among: [original], window: 8, bounds: .infinite, masks: []))
        let clipped = window.offsetBy(dx: 133, dy: 0)
        XCTAssertFalse(original.present(at: point, among: [original], window: 8, bounds: clipped, masks: []))
    }

    func testFractionalCoordinatesDoNotRejectAnIdenticalReadingOrRoundOutward() {
        let canvas = CGRect(x: 0, y: 0, width: 732, height: 488.8)
        for scale in [1.0, 1.25, 1.5, 2.0] {
            for width in 40...60 {
                let box = CGRect(x: 440/scale, y: 120/scale, width: Double(width)/scale, height: 30/scale)
                let a = VisualWord(text: "保存", rect: box, id: 1, confidence: 0.88)
                XCTAssertTrue(a.present(at: a.center, among: [a], window: 1, bounds: canvas, masks: []))
                let clipped = CGRect(x: box.minX.nextUp, y: 0, width: 732, height: 488.8)
                XCTAssertFalse(a.present(at: a.center, among: [a], window: 1, bounds: clipped, masks: []))
            }
        }
    }

    func testSyntheticProbesAndUncertainReadingsAreNotTargets() {
        for test in [word(id: 0), word(""), word(" \n"), word(confidence: 0.3),
                     VisualWord(text: "保存", rect: box, id: 8),
                     VisualWord(text: "保存", rect: .zero, id: 8, confidence: 1)] {
            XCTAssertFalse(test.present(at: point, among: [test], window: test.id, bounds: window, masks: []))
        }
        XCTAssertFalse(word("é").present(at: point, among: [word("e\u{301}")], window: 8, bounds: window, masks: []))
    }

    func testRecognizingOneBoxDoesNotCoverOtherGestures() {
        XCTAssertTrue(VisualWord.singleTap([:]))
        XCTAssertTrue(VisualWord.singleTap(["button": "left", "times": "1", "origin": "model"]))
        for key in ["hold", "to_x", "to_y", "onto", "onto_name", "button", "times"] {
            XCTAssertFalse(VisualWord.singleTap([key: "2"]))
        }
        XCTAssertFalse(VisualWord.singleTap(["button": "right"]))
    }

    func testDoNotPromoteAnUnrelatedControlFoundAtTheGuessedCoordinate() {
        XCTAssertTrue(VisualWord.identifies("保存按钮", label: "保存"))
        XCTAssertTrue(VisualWord.identifies("Play button", label: "Play"))
        XCTAssertTrue(VisualWord.identifies("＋", label: "＋"))
        for pair in [("", ""), ("", "发送"), ("保存", "提交"), ("撤销", "撤销删除"),
                     ("+1", "-1"), ("英语-C", "英语+C"), ("edit", "Editor"), ("e\u{301}", "é")] {
            XCTAssertFalse(VisualWord.identifies(pair.0, label: pair.1))
        }
    }

    func testEveryAncestorOfCanvasTextMustStillBePassive() {
        for role in ["AXImage", "AXGroup", "AXStaticText", "AXWebArea"] {
            XCTAssertTrue(VisualWord.passive(role, subrole: "", actions: []))
            XCTAssertFalse(VisualWord.passive(role, subrole: "AXTabButton", actions: []))
            for action in ["AXPress", "AXPick", "AXConfirm", "activate"] {
                XCTAssertFalse(VisualWord.passive(role, subrole: "", actions: [action]))
            }
        }
        for role in ["AXMenu", "AXSheet", "AXButton", "AXWindow", "AXTextField", "AXLink", "custom"] {
            XCTAssertFalse(VisualWord.passive(role, subrole: "", actions: []))
        }
    }

    func testWordCannotBorrowAuthorizationForAnotherLabel() {
        var a = word()
        let params = ["origin":"user", "grounding":"visual"]
        XCTAssertFalse(a.authorized(label: a.text, params: params))
        a.layout = layout()
        XCTAssertTrue(a.authorized(label: a.text, params: params))
        XCTAssertFalse(a.authorized(label: a.text, params: ["origin":"model", "grounding":"visual"]))
        XCTAssertFalse(a.authorized(label: "保存", params: params))
        XCTAssertFalse(a.authorized(label: nil, params: params))
        XCTAssertFalse(a.authorized(label: a.text, params: ["grounding":"blind"]))
        XCTAssertFalse(a.authorized(label: a.text, params: params.merging(["button":"right"]) { _, v in v }))
    }

    private func layout(pixel: Int? = nil, focus: UInt64 = 1, masks: [CGRect] = []) -> VisualLayout {
        var pixels = [UInt8](repeating: 0, count: 840*630)
        if let pixel { pixels[pixel] = 1 }
        let tiles = pixels.withUnsafeBytes {
            VisualTiles($0, width: 840, height: 630, row: 840, channels: 1, bounds: window)!
        }
        let sample = SceneSample(frameId: 1, capturedAt: 100, instance: 1, focusEpoch: focus, maskRev: 1, windowId: "A")
        return VisualLayout(tiles: tiles, camera: sample, masks: masks)
    }

    func testExplicitNumberCannotFollowIdenticalTextToAnotherRecord() {
        var a = word(), b = word()
        a.layout = layout()
        b.layout = layout()
        XCTAssertTrue(a.present(at: point, among: [b], window: 8, bounds: window, masks: []))
        for state in [nil, layout(pixel: 12), layout(pixel: 110*840+142), layout(focus: 2), layout(masks: [box])] {
            b.layout = state
            XCTAssertFalse(a.present(at: point, among: [b], window: 8, bounds: window, masks: []))
        }
    }
}
