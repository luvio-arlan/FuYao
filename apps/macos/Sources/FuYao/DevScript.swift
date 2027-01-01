#if FUYAO_DEV
import AppKit
import Carbon.HIToolbox
import FuYaoKit
import SwiftUI

/// 开发构建专用：按脚本驱动真实界面与真实引擎，用于截图走查和计时。发布构建不含这段代码。
@MainActor
enum DevScript {
    private static var rehearsal: Rehearsal?
    static var quiet: Bool { ProcessInfo.processInfo.environment["FUYAO_QUIET_UI"] == "1" }

    /// Render just our own windows behind the workspace without activation.
    static func park(_ w: NSWindow) {
        w.level = NSWindow.Level(rawValue: -1)
        w.ignoresMouseEvents = true
        w.orderBack(nil)
    }

    static func runIfAsked(_ d: AppDelegate) {
        guard let path = ProcessInfo.processInfo.environment["FUYAO_SCRIPT"], let s = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        Task {
            while d.engine.apps.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            for line in s.split(separator: "\n") where !line.hasPrefix("#") {
                let (op, arg) = (String(line.prefix { $0 != " " }), String(line.drop { $0 != " " }.dropFirst()))
                switch op {
                case "wait": try? await Task.sleep(for: .milliseconds(Int(arg) ?? 0))
                case "say": d.engine.submit(arg)
                case "searchsummary": Prefs.shared.search.summarize = true; Prefs.shared.search.provider = .wikipedia
                case "searchonly": Prefs.shared.search.summarize = false; Prefs.shared.search.provider = .wikipedia
                case "sources": print("source hosts:", d.engine.webResults.map(\.site)); fflush(stdout)
                case "lang": Prefs.shared.language = AppLanguage(rawValue: arg) ?? .system
                case "theme":
                    NSApp.appearance = arg == "dark" ? NSAppearance(named: .darkAqua) : arg == "light" ? NSAppearance(named: .aqua) : nil
                case "viewport":
                    let limit = arg.split(separator: " ").compactMap { Double($0) }
                    if limit.count == 2 { d.panel.viewport.limit = CGSize(width: max(300, limit[0]), height: max(260, limit[1])) }
                case "column": d.ui.quoteColumn = Int(arg)
                case "size": print("panel size:",d.panel.frame.size); fflush(stdout)
                case "pick": if let n = Int(arg) { d.engine.chooseNumber(n) }
                case "numbers": print("markers:",d.engine.numbers.map { "\($0.id) \($0.title)" }); fflush(stdout)
                case "draft": d.ui.draft = arg
                case "send":
                    // 走和按回车一样的路：收拢、滴落，再提交。
                    (d.ui.launch, d.ui.returning, d.ui.compact) = (.init(text: arg), true, true)
                    d.engine.submit(arg)
                case "film":
                    // film 哪一层 张数 间隔毫秒 路径前缀：连拍，看动画的每一步。
                    let a = arg.split(separator: " ", maxSplits: 3).map(String.init)
                    guard a.count == 4, let n = Int(a[1]), let gap = Int(a[2]) else { break }
                    Task {
                        for i in 0..<n {
                            let w = a[0] == "stage" ? d.stage.number : a[0] == "canvas" ? d.canvas.number : a[0] == "menu" ? MenuAnchor.number : a[0] == "settings" ? d.settings.number : d.panel.windowNumber
                            if w > 0 {
                                let p = Process()
                                p.executableURL = URL(filePath: "/usr/sbin/screencapture")
                                p.arguments = ["-x", "-o", "-l\(w)", "\(a[3])-\(String(format: "%02d", i)).png"]
                                try? p.run()
                            }
                            try? await Task.sleep(for: .milliseconds(gap))
                        }
                    }
                case "answer":
                    // 摆一段正在流出来的回答，不接模型。
                    let text = arg
                    Task { await d.engine.poseAnswer(text) }
                case "menu": NotificationCenter.default.post(name: .init("fuyao.dev.menu"), object: arg)
                case "vendor": NotificationCenter.default.post(name: .init("fuyao.dev.vendor"), object: arg)
                case "status": d.status.open(from: d.panel.contentView)
                case "menukey": MenuAnchor.drive(Int(arg) ?? 0)
                case "ask":
                    let a = arg.split(separator: "|").map(String.init)
                    d.engine.poseQuestion(a.first ?? "", Array(a.dropFirst()))
                case "center": Prefs.shared.center = arg != "off"
                case "erase": d.engine.eraseDrawing()
                case "input": print("draft:",d.ui.draft.debugDescription,"mode:",d.engine.interaction.rawValue); fflush(stdout)
                case "keyevent": Self.keyEvent(arg, window: d.panel)
                case "taskmode": d.engine.selectMode(Interaction(rawValue: arg) ?? .auto)
                case "settingsclose": d.settings.closeForReview()
                case "speak": try? await d.engine.speak(from: URL(filePath: arg))
                case "speakbg": Task { do { try await d.engine.speak(from: URL(filePath: arg)) } catch { print("speak failed:", error) } }
                case "attach": d.engine.attach(arg.split(separator: "|").map { URL(filePath: String($0)) })
                case "drop": d.engine.add(arg.split(separator: "|").map { URL(filePath: String($0)) })
                case "stop": d.engine.stop()
                case "approve", "approveIfReady", "decline":
                    if let prompt = d.engine.confirmation, op != "approveIfReady" || prompt.sheet != nil {
                        d.engine.answer(op != "decline", to: prompt)
                    }
                case "undo": d.engine.undo()
                case "sample": if let sample = TaskEngine.Sample(rawValue: arg) { d.engine.startSample(sample) }
                case "tryquotes":
                    print("tryquotes:", d.settings.startSample())
                    fflush(stdout)
                case "samplebook":
                    let env = ProcessInfo.processInfo.environment
                    guard quiet, env["FUYAO_PANEL_CHECK"] == "1", let dir = env["FUYAO_SUPPORT_DIR"],
                          d.engine.models.active == nil, d.engine.egressBytes == 0,
                          d.engine.current.map(\.status) == [.verified, .verified],
                          case .quotes(let table) = d.engine.result, let url = d.engine.delivery else { continue }
                    let copy = URL(filePath: dir).appending(path: table.lens.sort.rawValue + ".xlsx")
                    do { try FileManager.default.copyItem(at: url, to: copy) }
                    catch { print("samplebook failed to copy"); fflush(stdout) }
                case "reset": d.engine.reset()
                case "ledgerview": d.ui.showLedger = arg == "on"
                case "scene": (d.engine.ledger.scenario, d.engine.ledger.klass) = (String(arg.split(separator: " ")[0]), String(arg.split(separator: " ")[1]))
                case "focus":
                    if case .quotes(let t) = d.engine.result {
                        let p = arg.split(separator: ".").map(String.init)
                        if let r = t.rows.first(where: { "\($0.id)" == p[0] }), let c = r.cells.first(where: { $0.key == p[1] }) {
                            d.ui.focus = .init(id: arg, title: "\(r.short) \(t.columns.first { $0.key == c.key }?.label ?? "")", refs: c.refs, formula: c.formula)
                        }
                    }
                case "shot":
                    Self.shoot(d.panel.windowNumber, arg)
                case "print":
                    print(arg)
                    for s in d.engine.steps { print("  ", s.id, s.title, s.status, s.note, s.elapsed.map { String(format: "%.0fms", $0) } ?? "", s.undoable ? "undoable" : "") }
                    if let a = d.engine.answer { print("   answer:", a.outcome, a.text, "unverified:", a.unverified) }
                    if let c = d.engine.consent { print("   consent:", c) }
                    if let c = d.engine.confirmation { print("   confirm:", c.title, c.items) }
                    if let q = d.engine.question { print("   question:", q.text, q.options) }
                    print("   egress:", d.engine.egressBytes, "phase:", d.engine.phase, "habits:", d.engine.habits.map(\.example))
                    if let n = d.engine.notice { print("   notice:", n.text) }
                    print("   transcript:", d.engine.transcript)
                    fflush(stdout)
                case "importpack":
                    if let pack = d.engine.models.onDevicePack, ProcessInfo.processInfo.environment["FUYAO_SUPPORT_DIR"] != nil {
                        pack.install(from: URL(filePath: arg), into: d.engine.models)
                        while pack.isBusy { try? await Task.sleep(for: .milliseconds(50)) }
                        print("pack:", pack.installed, pack.stage, d.engine.models.active?.onDevice == true)
                    } else { print("pack: unavailable") }
                    fflush(stdout)
                case "settle":
                    let start = ContinuousClock.now
                    while d.engine.busy, d.engine.confirmation == nil, d.engine.consent == nil, d.engine.question == nil,
                          start.duration(to: .now) < .seconds(Int(arg) ?? 30) {
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    print("settled:", start.duration(to: .now))
                    fflush(stdout)
                case "model":
                    // model 名称|协议|地址|模型名：接一个本机的假服务，不碰钥匙串。
                    let p = arg.split(separator: "|").map(String.init)
                    d.engine.models.put(.init(id: p[0].lowercased(), name: p[0], dialect: .init(rawValue: p[1])!, baseUrl: p[2], model: p[3], vision: false, added: true))
                    d.engine.models.use(p[0].lowercased())
                case "allow":
                    if let card = d.engine.consent {
                        d.engine.reply(arg == "always" ? .always : arg == "words" ? .wordsOnly : .once, to: card.id)
                    }
                case "rehearse":
                    let r = Rehearsal()
                    if arg == "steady" { r.freezeClock() }
                    r.take(d.engine)
                    // 练习窗口就在扶摇自己进程里，高亮圈会被当成它多出来的窗口。
                    if arg == "noring" { d.engine.actuator.onCue = nil }
                    rehearsal = r
                case "draftcheck":
                    if let r = rehearsal {
                        let saved = r.checkDraft(arg,ledger:d.engine.ledger)
                        print("draftcheck saved=\(saved) sent=\(r.sent) ticking=\(r.clockRunning)")
                        fflush(stdout)
                    }
                case "boardshot": Self.shoot(rehearsal?.window.windowNumber ?? 0, arg)
                case "settings": d.settings.show(.init(rawValue: arg) ?? .general)
                case "setw":
                    let n = arg.split(separator: " ").compactMap { Double($0) }
                    if n.count == 2 { d.settings.resize(CGSize(width: n[0], height: n[1])) }
                case "idle":
                    let end = Date().addingTimeInterval(20)
                    while d.engine.busy, d.engine.confirmation == nil, d.engine.consent == nil, d.engine.question == nil, Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
                case "shotset": Self.shoot(d.settings.number, arg)
                case "compact": d.ui.compact = arg == "on"
                case "step":
                    let a = arg.split(separator: " ", maxSplits: 5).map(String.init)
                    let n = a.prefix(5).compactMap(Double.init)
                    guard n.count == 5, a.count == 6, (1...12).contains(n[0]) else { break }
                    d.marks.clear()
                    _ = d.marks.add(CGRect(x: n[1], y: n[2], width: n[3], height: n[4]), a[5], ordinal: Int(n[0]))
                case "point":
                    // point x y w h 说明：屏幕坐标，左上角为原点。
                    let a = arg.split(separator: " ", maxSplits: 4).map(String.init), n = a.prefix(4).compactMap(Double.init)
                    _ = d.marks.add(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), a.count > 4 ? a[4] : "")
                case "avoidcheck", "tapcheck":
                    guard let h = NSScreen.screens.first?.frame.maxY else { break }
                    let origin = d.panel.surfaceFrame
                    let target = CGRect(x: origin.midX - 31, y: origin.midY - 14, width: 62, height: 28)
                    var ax = target
                    ax.origin.y = h - target.maxY
                    let shown = d.marks.add(ax, "测试")
                    let moved = d.panel.surfaceFrame
                    var received = true
                    if op == "tapcheck" {
                        let old = d.ui.focusField
                        let pos = CGPoint(x: d.panel.frame.width / 2, y: d.panel.frame.height - FloatingPanel.inset - 23)
                        await Self.drag(d.panel, from: pos, by: .init(dx: 1, dy: 2))
                        received = d.ui.focusField == old + 1
                    }
                    d.marks.clear()
                    let ok = received && shown && !moved.intersects(target) && origin == d.panel.surfaceFrame
                    print(op, "panel avoidance", ok ? "pass" : "fail", origin, moved, d.panel.surfaceFrame)
                    fflush(stdout)
                case "shotmark": Self.shoot(d.marks.number, arg)
                case "home": d.panel.goHome()
                case "tell": d.engine.pose(arg)
                case "blur": d.panel.onResign()
                case "guide":
                    AccessGuide.shared.show(Self.grant(arg))
                    AccessGuide.shared.lead(Self.grant(arg))
                case "begin": AccessGuide.shared.begin(Self.grant(arg))
                case "may":
                    let t0 = Date(), m = AX.may(arg)
                    print("   may \(arg):", m, String(format: "%.2fms", Date().timeIntervalSince(t0) * 1000), "any:", AX.trusted, "all:", AX.everywhere, "screen:", CGPreflightScreenCaptureAccess(), "guide:", AccessGuide.shared.number); fflush(stdout)
                case "bar":
                    if let p = NSRunningApplication.runningApplications(withBundleIdentifier: arg).first?.processIdentifier { print("   bar:", AX.probe(p)); fflush(stdout) }
                case "shotguide": Self.shoot(AccessGuide.shared.number, arg)
                case "cue":
                    // cue press|type|up|down x y w h 名称：让指针走一趟，屏幕坐标，左上角为原点。
                    let a = arg.split(separator: " ").map(String.init), n = a.dropFirst().prefix(4).compactMap(Double.init)
                    let k: Actuator.Cue.Kind = switch a[0] { case "press": .press; case "type": .type; default: .scroll(up: a[0] == "up") }
                    print("   wait:", d.pointer.go(.init(kind: k, rect: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), title: a.dropFirst(5).joined(separator: " ")))); fflush(stdout)
                case "backdrop": Self.backdrop(d.panel)
                case "shotarea": await Self.area(arg)
                case "pace": Prefs.shared.pace = Pace(rawValue: arg) ?? .even
                case "live": d.ui.unfurled = true
                case "voicepose": d.engine.poseVoice(Float(arg))
                case "phrase": d.engine.poseVoice(0.4, phrase: arg)
                case "details": d.ui.showResult = arg == "on"
                case "surface":
                    let f = d.panel.surfaceFrame
                    print("surface", arg, f.minX, f.minY, f.width, f.height)
                    fflush(stdout)
                case "where": print("   panel:", d.panel.frame.origin, "compact:", d.ui.compact); fflush(stdout)
                case "drag":
                    // drag x y dx dy：在窗口里从这一点按住拖走，走真实的事件通路。
                    let n = arg.split(separator: " ").compactMap { Double($0) }
                    guard n.count == 4 else { print("drag expects x y dx dy"); break }
                    await Self.drag(d.panel, from: CGPoint(x: n[0], y: Double(d.panel.frame.height) - n[1]), by: CGVector(dx: n[2], dy: -n[3]))
                case "workForm":
                    let parts = arg.split(separator: "|")
                    if parts.count == 2, let pid = pid_t(parts[0]) {
                        Rehearsal.takeForm(d.engine, pid: pid, instance: String(parts[1]))
                    }
                case "work": Rehearsal.take(d.engine, pid: pid_t(arg)!)
                case "foregroundFixture":
                    // Match the production precondition for guide overlays.
                    guard !quiet, let pid = pid_t(arg),
                          let fixture = NSRunningApplication(processIdentifier: pid),
                          fixture.bundleIdentifier == "app.fuyao.target" else { break }
                    _ = d.panel.yield(typing: false)
                    let target = AXUIElementCreateApplication(pid)
                    AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    for _ in 0..<30 where !fixture.isActive {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    // Let AppKit deliver the deactivation of the previous front app.
                    try? await Task.sleep(for: .milliseconds(150))
                    d.panel.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(100))
                    print("fixture front:", fixture.isActive, "panel key:", d.panel.isKeyWindow)
                    fflush(stdout)
                case "front", "key":
                    // front 让扶摇自己到最前；key 只让面板接过键盘，别的应用仍在最前。
                    if op == "front" { NSApp.activate() }
                    d.panel.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(250))
                    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "app.fuyao.target"
                    print("   key:", d.panel.isKeyWindow, "front:", front ? "点击靶子" : "other"); fflush(stdout)
                case "roll":
                    // roll 进程号 x y：向另一个进程里的靶子滚轮，屏幕坐标，左上角为原点。
                    let n = arg.split(separator: " ").compactMap { Double($0) }
                    print("   roll", Keys.probe(CGPoint(x: n[1], y: n[2]), pid: pid_t(n[0]))); fflush(stdout)
                case "quit": NSApp.terminate(nil)
                default: print("unknown", op)
                }
            }
        }
    }

    private static func keyEvent(_ name: String, window: NSWindow) {
        let events: [String: (Int, String, NSEvent.ModifierFlags)] = [
            "return": (kVK_Return, "\r", []), "shiftreturn": (kVK_Return, "\r", .shift),
            "cmdreturn": (kVK_Return, "\r", .command), "escape": (kVK_Escape, "\u{1b}", []),
            "down": (kVK_DownArrow, "\u{F701}", [.function, .numericPad]),
            "up": (kVK_UpArrow, "\u{F700}", [.function, .numericPad]),
            "commands": (kVK_ANSI_Slash, "/", .command), "preferences": (kVK_ANSI_Comma, ",", .command),
            "auto": (kVK_ANSI_1, "1", .command), "ask": (kVK_ANSI_2, "2", .command), "guide": (kVK_ANSI_3, "3", .command),
        ]
        guard let (code, glyph, mods) = events[name] else { return }
        for k in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: k, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: glyph, charactersIgnoringModifiers: glyph,
                                        isARepeat: false, keyCode: UInt16(code)) { NSApp.sendEvent(e) }
        }
    }

    /// screen 是录屏，any 是由用户在弹窗里挑，其余当作「标识|名字」。
    private static func grant(_ s: String) -> Grant {
        let p = s.split(separator: "|").map(String.init)
        return s == "screen" ? .screen : .control(p.count == 2 ? .init(id: p[0], name: p[1]) : nil)
    }

    private static func drag(_ w: FloatingPanel, from p: CGPoint, by v: CGVector) async {
        let start = w.convertPoint(toScreen: p)
        func send(_ t: NSEvent.EventType, _ k: Double) async {
            let s = CGPoint(x: start.x + v.dx * k, y: start.y + v.dy * k)
            w.mouse = { s }
            if let e = NSEvent.mouseEvent(with: t, location: w.convertPoint(fromScreen: s), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.sendEvent(e) }
            try? await Task.sleep(for: .milliseconds(16))
        }
        await send(.leftMouseDown, 0)
        for i in 1...10 { await send(.leftMouseDragged, Double(i) / 10) }
        await send(.leftMouseUp, 1)
        w.mouse = { NSEvent.mouseLocation }
    }

    private static var paper: NSWindow?
    /// 在面板底下垫一小块彩色底，看玻璃透不透。只垫、只拍这一块，不盖住用户的屏幕，也拍不到别的窗口。
    private static func backdrop(_ panel: FloatingPanel) {
        paper?.close()
        let size = NSSize(width: 720, height: 300)
        let w = NSWindow(contentRect: NSRect(x: panel.frame.midX - 360, y: panel.frame.maxY - size.height - 6, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(hex: 0xCFE3FF), Color(hex: 0xF7E6EE), Color(hex: 0xFFF1D8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 14) { ForEach(0..<9, id: \.self) { _ in Text("春江潮水连海平，海上明月共潮生。滟滟随波千万里，何处春江无月明。").font(.system(size: 18)).foregroundStyle(Color(hex: 0x33405F)).fixedSize() } }.padding(14)
            Circle().fill(Color(hex: 0x4584F6)).frame(width: 90).offset(x: 220, y: 20)
            Circle().fill(Color(hex: 0xEB6870)).frame(width: 70).offset(x: 430, y: 30)
        }.frame(width: size.width, height: size.height).clipped())
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 2)
        w.ignoresMouseEvents = true
        w.orderFrontRegardless()
        panel.level = .floating
        panel.orderFrontRegardless()
        paper = w
    }

    /// shotarea 路径：只拍垫了底的那一块。
    private static func area(_ path: String) async {
        guard let f = paper?.frame, let h = NSScreen.screens.first?.frame.height else { return }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R\(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))", path]
        await withCheckedContinuation { c in
            p.terminationHandler = { _ in c.resume() }
            do { try p.run() } catch { c.resume() }
        }
    }

    private static func shoot(_ window: Int, _ path: String) {
        guard window > 0, NSApp.windows.contains(where: { $0.windowNumber == window && $0.isVisible }) else { print("No visible test window"); return }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(window)", path]
        do { try p.run(); p.waitUntilExit() } catch { print("Screen capture failed:", error) }
    }
}
#endif
