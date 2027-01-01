import AppKit
import XCTest
@testable import FuYaoKit

/// 一扇画出来的播放器窗口：控件树里什么都没有，只有图标和字。
@MainActor
private struct Board {
    let bounds = CGRect(x: 140, y: 90, width: 1180, height: 760)
    var image: CGImage
    var icons: [(name: String, center: CGPoint, size: CGSize)] = []
    var words: [WindowWords.Word] = []

    init(dark: Bool) {
        let w = Int(bounds.width) * 2, h = Int(bounds.height) * 2
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        c.setFillColor(CGColor(gray: dark ? 0.12 : 0.98, alpha: 1))
        c.fill(CGRect(origin: .zero, size: bounds.size))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        defer { NSGraphicsContext.current = nil }
        let ink = NSColor(white: dark ? 0.85 : 0.2, alpha: 1)
        var made: [(String, CGPoint, CGSize)] = []
        func symbol(_ name: String, _ s: String, _ x: CGFloat, _ y: CGFloat, _ pt: CGFloat = 17) {
            let i = NSImage(systemSymbolName: s, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: pt, weight: .regular).applying(.init(paletteColors: [ink])))!
            i.draw(in: CGRect(x: x - i.size.width / 2, y: 760 - y - i.size.height / 2, width: i.size.width, height: i.size.height))
            made.append((name, CGPoint(x: 140 + x, y: 90 + y), i.size))
        }
        for (i, s) in ["shuffle", "backward.end.fill", "play.fill", "forward.end.fill", "repeat", "speaker.wave.2", "list.bullet"].enumerated() { symbol(s, s, 420 + CGFloat(i) * 54, 715) }
        for row in 0..<8 {
            for (i, s) in ["heart", "arrow.down.to.line", "plus", "ellipsis"].enumerated() { symbol("\(s)-\(row)", s, 820 + CGFloat(i) * 46, 200 + CGFloat(row) * 52, 14) }
        }
        icons = made.map { (name: $0.0, center: $0.1, size: $0.2) }
        for row in 0..<8 {
            let t = "歌曲名字第\(row)首"
            NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: ink]).draw(at: CGPoint(x: 260, y: 760 - 200 - CGFloat(row) * 52 - 9))
            words.append(.init(text: t, rect: CGRect(x: 400, y: 90 + 191 + CGFloat(row) * 52, width: 110, height: 18), id: 7))
        }
        image = c.makeImage()!
    }

    var frame: WindowCapture.Frame { .init(image: image, bounds: bounds, id: 7) }
    var shot: Scan.Shot {
        var s = Scan.Shot()
        s.elements = [Scan.Raw(role: "AXWindow")]
        s.frames = [bounds]
        return s
    }
}

@MainActor
final class EyesTests: XCTestCase {
    func testDrawnIconsAreFoundInLightAndDarkWindows() {
        for dark in [false, true] {
            let b = Board(dark: dark)
            let found = Eyes.marks(b.shot, b.words, b.frame, in: b.bounds)
            for i in b.icons {
                let m = found.filter { $0.kind == .icon }.min { hypot($0.center.x - i.center.x, $0.center.y - i.center.y) < hypot($1.center.x - i.center.x, $1.center.y - i.center.y) }
                let off = m.map { hypot($0.center.x - i.center.x, $0.center.y - i.center.y) } ?? 999
                XCTAssertLessThan(off, 4, "\(i.name) dark=\(dark)")
            }
            XCTAssertFalse(found.contains { $0.kind == .icon && $0.rect.intersects(b.words[0].rect) })
        }
    }

    func testNamesAndNeighboursResolveWithoutGuessing() {
        let a = Eyes.Mark(kind: .control, name: "播放全部", rect: CGRect(x: 100, y: 100, width: 80, height: 30))
        let b = Eyes.Mark(kind: .word, name: "下载", rect: CGRect(x: 200, y: 100, width: 40, height: 20)), c = Eyes.Mark(kind: .word, name: "下载", rect: CGRect(x: 400, y: 100, width: 40, height: 20))
        XCTAssertEqual(Eyes.named("「播放全部」按钮", [a, b, c], near: CGPoint(x: 150, y: 150), reach: 200), a)
        XCTAssertNil(Eyes.named("下载", [a, b, c], near: CGPoint(x: 210, y: 105), reach: 200), "两处同名，不替模型挑")
        XCTAssertNil(Eyes.named("播放全部", [a], near: CGPoint(x: 900, y: 700), reach: 200), "离它说的位置太远，不敢认")
        XCTAssertEqual(Eyes.snap(CGPoint(x: 184, y: 112), [a, b, c]), a)
        XCTAssertNil(Eyes.snap(CGPoint(x: 190, y: 110), [a, b, c]), "夹在两个中间，没定准")
        XCTAssertNil(Eyes.snap(CGPoint(x: 300, y: 300), [a, b, c]))
    }

    func testRepliesAreReadStrictly() {
        XCTAssertEqual(Glance.read("{\"n\":3}"), .mark(3))
        XCTAssertEqual(Glance.read("好的 {\"n\": 0}"), .absent)
        XCTAssertEqual(Glance.read("```json\n{\"x\":510,\"y\":240.5}\n```"), .spot(CGPoint(x: 510, y: 240.5)))
        for t in ["3", "", "{\"x\":1}", "{n:3}"] { XCTAssertNil(Glance.read(t), t) }
    }

    func testZoomStaysInsideTheWindowAndTagsAreDrawn() throws {
        let b = Board(dark: false)
        for p in [CGPoint(x: 141, y: 91), CGPoint(x: 1319, y: 849), CGPoint(x: 700, y: 400)] {
            let a = Eyes.area(around: p, share: 0.3, in: b.bounds)
            XCTAssertTrue(b.bounds.contains(a) && a.insetBy(dx: -1, dy: -1).contains(p))
            XCTAssertEqual(a.width, b.bounds.width * 0.3, accuracy: 2)
        }
        let area = Eyes.area(around: b.icons[2].center, share: 0.3, in: b.bounds)
        let marks = Eyes.marks(b.shot, b.words, b.frame, in: area)
        let image = try XCTUnwrap(Eyes.tagged(b.image, bounds: b.bounds, area: area, marks: marks))
        XCTAssertEqual(max(image.width, image.height), 1132, accuracy: 60)
        if let out = ProcessInfo.processInfo.environment["FUYAO_TAGGED"] { try Eyes.jpeg(image)?.write(to: URL(filePath: out)) }
    }

    private typealias Answer = @MainActor (String, CGRect, [Eyes.Mark], Data, ModelProfile) async throws -> Glance?

    /// 一个看得不准的模型，在它看到的那张图上，估的位置带着固定比例的误差。
    private func engine(_ b: Board, blur: Double, _ g: SeededGenerator, tags: Bool = true) -> (TaskEngine, (CGPoint, CGRect) -> CGPoint, Answer) {
        let e = TaskEngine(support: nil), box = Box(g)
        e.models.put(.init(id: "eye", name: "看图", dialect: .chat, baseUrl: "http://127.0.0.1:9/v1", model: "eye", vision: true, added: true))
        func sees(_ t: CGPoint, _ area: CGRect) -> CGPoint {
            CGPoint(x: t.x + box.normal() * blur * area.width, y: t.y + box.normal() * blur * area.height)
        }
        let answer: Answer = { note, area, marks, _, _ in
            guard let t = b.icons.first(where: { $0.name == note })?.center, area.contains(t) else { return .absent }
            let p = sees(t, area)
            if tags, let i = marks.indices.min(by: { hypot(marks[$0].center.x - p.x, marks[$0].center.y - p.y) < hypot(marks[$1].center.x - p.x, marks[$1].center.y - p.y) }) { return .mark(i + 1) }
            return .spot(CGPoint(x: (p.x - area.minX) / area.width * 1000, y: (p.y - area.minY) / area.height * 1000))
        }
        return (e, sees, answer)
    }

    func testABlurryModelStillLandsOnTheRightIcon() async throws {
        let b = Board(dark: true)
        for blur in [0.01, 0.02, 0.03] {
            let (e, sees, answer) = engine(b, blur: blur, SeededGenerator(seed: 11), tags: false)
            var (direct, aimed, calls, n) = (0, 0, 0, 0)
            for i in b.icons {
                let g = sees(i.center, b.bounds), hit = CGRect(x: i.center.x - 11, y: i.center.y - 11, width: 22, height: 22)
                if hit.contains(g) { direct += 1 }
                let a = try await e.locate(min(1000, max(0, (g.x - b.bounds.minX) / b.bounds.width * 1000)), min(1000, max(0, (g.y - b.bounds.minY) / b.bounds.height * 1000)), note: i.name, in: b.bounds, b.shot, frame: b.frame, words: b.words, check: {}, ask: answer)
                if let a { calls += a.asked; if hit.contains(a.point) { aimed += 1 } }
                n += 1
            }
            print("模拟 blur \(blur): 直接点 \(direct)/\(n) → 放大核对 \(aimed)/\(n)，平均多问 \(Double(calls) / Double(n))")
            XCTAssertGreaterThan(aimed, direct)
            XCTAssertGreaterThanOrEqual(Double(aimed) / Double(n), blur > 0.025 ? 0.7 : 0.88)
        }
    }

    func testSomethingThatIsNotThereIsNotClicked() async throws {
        let b = Board(dark: false), (e, _, answer) = engine(b, blur: 0.01, SeededGenerator(seed: 2))
        let a = try await e.locate(500, 500, note: "并不存在的按钮", in: b.bounds, b.shot, frame: b.frame, words: b.words, check: {}, ask: answer)
        XCTAssertNil(a)
        // 名字独一份的字，一次都不用问。
        let w = try await e.locate(330, 260, note: "歌曲名字第1首", in: b.bounds, b.shot, frame: b.frame, words: b.words, check: {}, ask: answer)
        XCTAssertEqual(w?.asked, 0)
        XCTAssertEqual(w?.point, CGPoint(x: b.words[1].rect.midX, y: b.words[1].rect.midY))
    }

    func testRetiringTheImageWhileZoomIsPendingDiscardsTheAnswer() async throws {
        let b = Board(dark: false)
        let (task, _, _) = engine(b, blur: 0.01, SeededGenerator(seed: 4))
        var live = true
        do {
            _ = try await task.locate(500, 500, note: "确认陌生图标", in: b.bounds, b.shot,
                                        frame: b.frame, words: b.words, check: {
                if !live { throw AX.Failure.changed }
            }) { _, _, _, _, _ in
                live = false
                return .spot(CGPoint(x: 500, y: 500))
            }
            XCTFail("A stale mark must not become an aim")
        } catch AX.Failure.changed {
            XCTAssertFalse(live)
        }
    }

    func testTheEyeChartMeasuresErrorAndCoordinateHabits() throws {
        var g = SeededGenerator(seed: 5)
        let (image, truth) = try XCTUnwrap(Eyesight.chart(&g))
        XCTAssertEqual(truth.count, 8)
        if let out = ProcessInfo.processInfo.environment["FUYAO_CHART"] { try Eyes.jpeg(image)?.write(to: URL(filePath: out)) }
        func reply(_ f: (CGPoint) -> [Double]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: truth.mapValues(f)), as: UTF8.self) }
        let fine = try XCTUnwrap(Eyesight.grade(reply { [$0.x * 1000 + 2, $0.y * 1000 - 3] }, truth: truth))
        XCTAssertEqual(fine.level, .sharp)
        XCTAssertEqual(fine.place(500, 250), CGPoint(x: 0.5, y: 0.25))
        let pixels = try XCTUnwrap(Eyesight.grade(reply { [$0.x * 1280, $0.y * 800] }, truth: truth))
        XCTAssertEqual(pixels.level, .sharp)
        XCTAssertEqual(pixels.place(640, 200), CGPoint(x: 0.5, y: 0.25))
        let flipped = try XCTUnwrap(Eyesight.grade(reply { [$0.y * 1000, $0.x * 1000] }, truth: truth))
        XCTAssertEqual(flipped.place(250, 500), CGPoint(x: 0.5, y: 0.25))
        let rough = try XCTUnwrap(Eyesight.grade(reply { [$0.x * 1000 + 15, $0.y * 1000 + 5] }, truth: truth))
        XCTAssertEqual(rough.level, .fair)
        XCTAssertEqual(Eyesight.grade(reply { _ in [500, 500] }, truth: truth)?.level, .coarse)
        XCTAssertEqual(Eyesight.grade("{}", truth: truth)?.level, .coarse)
        XCTAssertNil(Eyesight.grade("看不清", truth: truth))
    }

    func testMotionIgnoresWhatWasAlreadyMoving() {
        var m = Motion()
        let n = Motion.columns * Motion.rows
        var g = [Motion.Cell](repeating: .init(200, 200, 200), count: n)
        var now = 0.0
        m.push(g, at: now)
        // 第 100 格是一直在走的进度条。
        for k in 1...12 { now += 100; g[100] = .init(Float(k * 17 % 255), 0, 0); m.push(g, at: now) }
        XCTAssertTrue(m.restless(at: now)[100])
        let mark = m.mark(at: now)
        now += 100; g[100] = .init(9, 200, 30); m.push(g, at: now)
        XCTAssertNil(m.effect(since: mark))
        XCTAssertGreaterThan(now - m.stillSince, 500, "进度条在走，也算安定")
        // 点了以后，别处亮了一格。
        let i = 20 * Motion.columns + 30
        now += 100; g[i] = .init(240, 60, 60); m.push(g, at: now)
        XCTAssertNotNil(m.effect(since: mark))
        let own = CGRect(x: 30.0 / 48, y: 20.0 / 30, width: 1.0 / 48, height: 1.0 / 30)
        XCTAssertNil(m.effect(since: mark, outside: own), "只有按钮自己变色，不能证明点成了")
        XCTAssertEqual(now, m.stillSince)
    }

    func testOnlyASmallChangeIsEnlarged() {
        let a = Board(dark: false), b = Board(dark: true)
        XCTAssertNil(Eyes.changed(a.image, a.image, bounds: a.bounds))
        XCTAssertNil(Eyes.changed(a.image, b.image, bounds: a.bounds), "整页都变了，不用再放大")
        let c = CGContext(data: nil, width: a.image.width, height: a.image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(a.image, in: CGRect(x: 0, y: 0, width: a.image.width, height: a.image.height))
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 200, y: 200, width: 120, height: 80))
        let r = Eyes.changed(a.image, c.makeImage()!, bounds: a.bounds)
        XCTAssertEqual(r?.midX ?? 0, 140 + 130, accuracy: 30)
        XCTAssertEqual(r?.midY ?? 0, 90 + 640, accuracy: 30)
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private final class Box {
    var g: SeededGenerator
    init(_ g: SeededGenerator) { self.g = g }
    func normal() -> Double {
        let u = Double.random(in: 1e-9..<1, using: &g), v = Double.random(in: 0..<1, using: &g)
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}
