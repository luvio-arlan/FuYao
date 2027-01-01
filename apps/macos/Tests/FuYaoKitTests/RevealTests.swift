import XCTest

@testable import FuYaoKit

/// 自绘应用：控件树里没有的输入框和按钮，按位置问到以后补进同一份观察。
final class RevealTests: XCTestCase {
    private let window = CGRect(x: 100, y: 100, width: 1000, height: 700)

    private func shot() -> Scan.Shot {
        var s = Scan.Shot()
        s.elements = [Scan.Raw(role: "AXWindow", label: "播放器")]
        s.refs = [AXUIElementCreateApplication(1)]
        s.frames = [window]
        return s
    }

    private func hit(_ n: pid_t, _ role: String, _ label: String, _ frame: CGRect, secret: Bool = false) -> Scan.Hit {
        let edit = Scan.editable.contains(role)
        let fields = [role, "", "", "", "", "", "", "", "", "", "", label] as [AnyObject]
        return Scan.Hit(element: AXUIElementCreateApplication(n), node: Scan.Raw(role: role, label: label, press: !edit, edit: edit, secret: secret),
                        frame: frame, stamp: ControlStamp(observed: fields, editable: edit)!)
    }

    private func word(_ text: String, _ x: CGFloat, _ y: CGFloat) -> WindowWords.Word {
        .init(text: text, rect: CGRect(x: x, y: y, width: 80, height: 20), id: 7)
    }

    func testAHiddenSearchFieldBecomesARealControl() {
        var s = shot()
        let field = CGRect(x: 300, y: 120, width: 200, height: 30)
        let rest = Scan.adopt([hit(2, "AXTextField", "搜索音乐", field)], into: &s, words: [word("搜索音乐", 320, 125), word("喜欢", 320, 300)])
        XCTAssertEqual(s.elements.last?.label, "搜索音乐")
        XCTAssertEqual(s.elements.last?.edit, true)
        XCTAssertEqual(s.elements.last?.parent, 0)
        XCTAssertEqual(s.frames.last, field)
        XCTAssertNotNil(s.stamps[1], "没有身份的控件不能绑定")
        XCTAssertEqual(rest.map(\.text), ["喜欢"], "已经是控件的，不再当成画面文字")
        XCTAssertEqual([s.elements.count, s.refs.count, s.frames.count], [2, 2, 2])
    }

    /// 窗口一放大，露出一排有名字的链接，看着什么都有，搜索框却还是不在里面。
    func testManyNamedLinksDoNotExcuseAMissingSearchField() {
        var s = shot()
        for i in 0..<12 {
            s.elements.append(Scan.Raw(role: "AXLink", label: "封面播放", press: true, parent: 0))
            s.refs.append(AXUIElementCreateApplication(pid_t(10 + i)))
            s.frames.append(CGRect(x: 120 + 75 * CGFloat(i), y: 300, width: 70, height: 60))
        }
        XCTAssertFalse(s.isPoor, "只数个数，会以为控件是全的")
        let words = [word("搜索音乐", 320, 125), word("封面", 125, 310)]
        XCTAssertEqual(words.filter { !s.explains($0) }.map(\.text), ["搜索音乐"])
    }

    @MainActor func testAnAuditLastsOnlyWhileTheWindowStaysTheSame() {
        var s = shot()
        XCTAssertTrue(Audit(s, short: false).clears(s))
        XCTAssertFalse(Audit(s, short: true).clears(s))
        let was = Audit(s, short: false)
        s.frames[0].size.width += 300
        XCTAssertFalse(was.clears(s), "窗口放大了，要重新对")
    }

    func testAPositionExpiresWhenThePageTurns() {
        let old = (1...10).map { word("歌单\($0)号", 200, 40 * CGFloat($0) + 100) }
        let was = Basis(shot(), old, pictured: true)
        XCTAssertFalse(was.turned(shot(), old))
        XCTAssertFalse(was.turned(shot(), Array(old.dropLast(2)) + [word("已添加", 300, 300)]), "零星变化不算换页")
        XCTAssertTrue(was.turned(shot(), (1...10).map { word("周杰伦的歌\($0)", 200, 40 * CGFloat($0) + 100) }))
        var wide = shot()
        wide.frames[0].size.width += 300
        XCTAssertTrue(was.turned(wide, old))
    }

    func testANamelessButtonTakesTheWordOnIt() {
        var s = shot()
        _ = Scan.adopt([hit(2, "AXButton", "", CGRect(x: 300, y: 200, width: 120, height: 34))], into: &s, words: [word("播放", 320, 207)])
        XCTAssertEqual(s.elements.last?.label, "播放")
    }

    func testPanelsPasswordsDuplicatesAndOutsidersStayOut() {
        var s = shot()
        let small = CGRect(x: 300, y: 200, width: 120, height: 34), words = [word("一", 310, 205), word("播放", 310, 400)]
        let rest = Scan.adopt([
            hit(1, "AXButton", "已经有了", small),
            hit(2, "AXGroup", "整块底板", window.insetBy(dx: 20, dy: 20)),
            hit(3, "AXTextField", "密码", small, secret: true),
            hit(4, "AXButton", "窗口外面", CGRect(x: 3000, y: 200, width: 50, height: 20)),
        ], into: &s, words: words)
        XCTAssertEqual(s.elements.count, 1)
        XCTAssertEqual(rest, words)
    }

    func testOnlyARealChangeOfWordsCounts() {
        let old = [word("还没有播放", 120, 300), word("播放全部", 120, 200), word("01:44", 500, 600), word("西楼儿女", 300, 600)]
        let jitter = [word("还没有播於", 121, 300), word("播放全部", 120, 200), word("01:45", 500, 600), word("西楼儿女", 300, 600)]
        XCTAssertFalse(WindowWords.changed(from: old, to: jitter), "认字差一笔、时间自己在走，都不是做成的证据")
        let played = [word("正在播放晴天", 120, 300), word("播放全部", 120, 200), word("00:01", 500, 600), word("晴天", 300, 600)]
        XCTAssertTrue(WindowWords.changed(from: old, to: played))
    }

    /// 英文界面也要看得懂中文应用。
    func testChineseIsReadWhateverTheInterfaceLanguage() throws {
        let c = try XCTUnwrap(CGContext(data: nil, width: 600, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 600, height: 160))
        for (text, y) in [("搜索音乐", 100.0), ("Play all", 30.0)] {
            c.textPosition = CGPoint(x: 30, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 36)])), c)
        }
        let frame = WindowCapture.Frame(image: try XCTUnwrap(c.makeImage()), bounds: CGRect(x: 0, y: 0, width: 300, height: 80), id: 1)
        AppLanguage.apply(.english)
        defer { AppLanguage.apply(.system) }
        let seen = try WindowWords.words(frame, excluding: []).map(\.text)
        XCTAssertEqual(seen, ["搜索音乐", "Play all"])
    }

    func testVisionCropKeepsWindowCoordinatesSuffixAndMasks() throws {
        let size = CGSize(width: 1664, height: 1024)
        let bounds = CGRect(x: -1155.25, y: -405.5, width: size.width/1.6, height: size.height/1.6)
        func scene(_ text: String) throws -> WindowCapture.Frame {
            let c = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fill(CGRect(origin: .zero, size: size))
            for (s, x, y) in [(text, 630, 303), ("保存", 42, 810)] {
                c.textPosition = CGPoint(x: x, y: y)
                let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 42)])
                CTLineDraw(CTLineCreateWithAttributedString(t), c)
            }
            return WindowCapture.Frame(image: try XCTUnwrap(c.makeImage()), bounds: bounds, id: 7)
        }
        let frame = try scene("保存")
        let words = try WindowWords.words(frame, excluding: [])
        let target = try XCTUnwrap(words.first { $0.text == "保存" && $0.center.y > bounds.midY })
        let local = try WindowWords.words(frame, excluding: [], around: target.rect)
        XCTAssertEqual(local.count, 1)
        XCTAssertTrue(target.present(at: target.center, among: local, window: 7, bounds: bounds, masks: []))
        let changed = try WindowWords.words(scene("保存并发送"), excluding: [], around: target.rect)
        XCTAssertFalse(target.present(at: target.center, among: changed, window: 7, bounds: bounds, masks: []))
        // The same label elsewhere cannot stand in for the missing target.
        let removed = try WindowWords.words(scene(""), excluding: [], around: target.rect)
        XCTAssertTrue(removed.isEmpty)
        XCTAssertFalse(target.present(at: target.center, among: removed, window: 7, bounds: bounds, masks: []))
        XCTAssertTrue(try WindowWords.words(frame, excluding: [target.rect], around: target.rect).isEmpty)
        XCTAssertThrowsError(try WindowWords.words(frame, excluding: [], around: .null))
    }
}

extension RevealTests {
    func testVisualProposalNeedsBothTheRequestedAndRefreshedScene() {
        var s = shot()
        s.windowRef = s.refs[0]
        var clock = SceneClock<Int>()
        s.sample = clock.capture(instance: 1, window: "fixture", focus: 1, at: 100)
        let rect = CGRect(x: 240, y: 140, width: 80, height: 20)
        let word = VisualWord(text: "保存", rect: rect, id: 7, confidence: 1)
        let request = Basis(s, [word], pictured: true)
        var now = s
        now.sample = clock.capture(instance: 1, window: "fixture", focus: 1, at: 101)
        XCTAssertTrue(request.saw(word, in: now))
        XCTAssertFalse(Basis(s, [], pictured: true).saw(word, in: now))
        XCTAssertFalse(Basis(s, [word, word], pictured: true).saw(word, in: now))
        XCTAssertFalse(Basis(s, [word], pictured: false).saw(word, in: now))
        XCTAssertFalse(request.saw(.init(text: "发送", rect: rect, id: 7, confidence: 1), in: now))
        now.sample = clock.capture(instance: 1, window: "fixture", focus: 2, at: 102)
        XCTAssertFalse(request.saw(word, in: now))

        _ = Scan.adopt([hit(2, "AXButton", "保存", rect)], into: &s, words: [])
        let native = Basis(s, [], pictured: true)
        XCTAssertTrue(native.sawControl(1, in: s))
        now = s
        now.refs[1] = AXUIElementCreateApplication(3)
        XCTAssertFalse(native.sawControl(1, in: now))
        now = s
        now.elements[1].label = "保存并发送"
        XCTAssertFalse(native.sawControl(1, in: now))
        now = s
        now.frames[1] = rect.offsetBy(dx: 3, dy: 0)
        XCTAssertFalse(native.sawControl(1, in: now))
    }

    func testProviderBasisTracksAXObjectsAcrossRawSlotReuse() {
        var s = shot()
        s.windowRef = s.refs[0]
        var clock = SceneClock<Int>()
        s.sample = clock.capture(instance: 1, window: "fixture", focus: 1, at: 100)
        for i in [2,3] {
            s.elements.append(.init(role: "AXButton", label: "选择", press: true))
            s.refs.append(AXUIElementCreateApplication(pid_t(i)))
        }
        let request = Basis(s, [], pictured: false)
        var moved = s
        moved.refs.swapAt(1,2)
        moved.sample = clock.capture(instance: 1, window: "fixture", focus: 1, at: 101)
        let reply: [String:Any] = ["issuedSample": s.sample!.json, "sample": moved.sample!.json, "verb": "click",
                                   "issuedRaw": 1, "target": ["raw": 2]]
        XCTAssertTrue(request.matches(reply, shot: moved, words: []))
        moved.refs[2] = AXUIElementCreateApplication(4)
        XCTAssertFalse(request.matches(reply, shot: moved, words: []))
        XCTAssertFalse(request.matches(reply, shot: s, words: []))
    }
}
