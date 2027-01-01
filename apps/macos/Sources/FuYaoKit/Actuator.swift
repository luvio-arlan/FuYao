import AppKit

/// 执行面：把已过闸的派发变成系统动作，并回读证据。不判断该不该做，那是核心的事。
@MainActor
public final class Actuator {
    public struct Outcome: Sendable {
        /// 平台能给出的撤销方式；nil 表示无法撤销。
        var undoKind: String?
        var detail: String?
        /// 实际用的是哪种办法。记进账本，没做成时好查原因。
        var way = ""
        var unobservable = false
    }

    /// 撤销所需的前像，只存内存。
    enum Before {
        case launched(String)
        case quit(String)
        case created(URL)
        case replaced(URL, Data)
        case trashed([(URL, URL)])
        case text(Binding)
        case framed(Binding, CGRect)
    }

    var before: [String: Before] = [:]
    var started = Set<String>()
    /// Exact post-images prevent Undo from overwriting the user's subsequent work.
    private var written: [String: String] = [:]
    func verifiedText(for action: String) -> String? { written[action] }
    private var files: [String: String] = [:]
    var fileEffects: [String: FileEffects] = [:]
    var originals: [String: String] = [:]

    /// 待写入的内容按动作存放；核心与账本只见到路径和哈希。
    var payloads: [String: Data] = [:]
    var apps: [String: InstalledApp] = [:]
    /// 语义动作的对象：面板唤起前用户正在用的应用。
    var workingApp: NSRunningApplication?
    #if DEBUG || FUYAO_DEV
    var formAdapter: FormAdapter?
    #else
    let formAdapter: FormAdapter? = nil
    #endif
    public var hasTarget: Bool { workingApp != nil }
    var bindings: [String: Binding] = [:]
    var visual: [String: WindowWords.Word] = [:]
    /// 拖动松手的地方，或者要滚的那一处。落在控件上时，动手前再核对它没有挪动。
    struct End { let point: CGPoint; var element: AXUIElement?; var frame: CGRect? }
    var ends: [String: End] = [:]
    /// Only while posting the single press. A page-level similarity score
    /// cannot authorize a point, even on an otherwise empty canvas.
    private var visualReads: [String: WindowCapture.Frame] = [:]
    /// 一直看着正在操作的窗口。
    let gaze = Gaze()
    private var sights: [String: [WindowWords.Word]] = [:]
    /// 界面只画在画面上的应用。它的变化控件树看不出来，核实时要连画面上的字一起看。
    var painted: pid_t?
    /// 为了点一下，临时从它那里借来了前台。
    private var lender: NSRunningApplication?
    private var glances: [String: ContinuousClock.Instant] = [:]
    var frames: [String: CGRect] = [:]
    /// 上一次看完、之后什么都没做时的样子。
    var rest: (pid: pid_t, print: Scan.Print)?
    private var prints: [String: Scan.Print] = [:]
    private var bars: [String: (pane: AX.Scroller, value: Double, place: [CGFloat])] = [:]
    /// 点击想要的结果：光标进到输入框里，或者这一行被选中。
    private var clicks: [String: BoundClick] = [:]
    private var aims: [String: AXUIElement] = [:]
    /// 撤销之后要看的东西：文字回到了原样没有，应用重新开了没有。
    var back: [String: () -> Bool] = [:]
    private var typed: [String: (into: AXUIElement, old: String, expected: String?)] = [:]
    /// 要在这里动手了。返回指针到达还要多少秒；动作等它到了再做，看到的和发生的才是同一件事。
    public var onCue: ((Cue) -> Double)?
    public var onCueResult: ((UUID, Bool) -> Void)?
    var onPointerWait: ((String, Double) -> Void)?
    private var pendingCue: (action: String, ticket: UUID)?

    /// 要把真正的点击交给别的应用了：扶摇先放开键盘。返回假表示用户正在扶摇里打字，这时候不抢。
    public var onYield: (() -> Bool)?

    public struct Cue {
        public enum Kind: Equatable { case press, type, scroll(up: Bool) }
        public let kind: Kind
        /// 屏幕坐标，左上角为原点。
        public let rect: CGRect
        public let title: String
        /// A nil ticket is a local settings preview, never a platform action.
        public let ticket: UUID?
        public let reversible: Bool

        public init(kind: Kind, rect: CGRect, title: String) {
            self.init(kind:kind,rect:rect,title:title,ticket:nil,reversible:false)
        }

        fileprivate init(kind: Kind, rect: CGRect, title: String, ticket: UUID?, reversible: Bool) {
            (self.kind, self.rect, self.title) = (kind, rect, title)
            self.ticket = ticket
            self.reversible = reversible
        }
    }

    /// 指针在路上的时候，别的准备照做；到点再动手。中途叫停就不动。
    private func cue(_ action: String, _ kind: Cue.Kind, _ rect: CGRect?, _ title: String,
                     reversible: Bool = false) -> ContinuousClock.Instant? {
        guard let rect, rect.isUsable, let onCue, !Task.isCancelled else { return nil }
        let id = UUID()
        pendingCue = (action, id)
        let wait = onCue(Cue(kind:kind, rect:rect, title:title, ticket:id, reversible:reversible))
        guard wait.isFinite, wait > 0 else {
            onPointerWait?(action,0)
            return nil
        }
        return .now + .seconds(min(wait,0.9))
    }

    private func arrive(_ due: ContinuousClock.Instant?) async throws {
        if let due, let cue = pendingCue {
            let start = Ledger.now
            defer { onPointerWait?(cue.action,Ledger.now - start) }
            try await Task.sleep(until: due, clock: .continuous)
        }
        try Task.checkCancellation()
    }

    func cancelCue() {
        guard let cue = pendingCue else { return }
        pendingCue = nil
        onCueResult?(cue.ticket,false)
    }

    static func running(_ id: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first { !$0.isTerminated }
    }

    /// `visible`：在运行且屏幕上有窗口。只读窗口归属与大小，不读画面。
    static func state(ofApp id: String) -> String {
        guard let app = running(id) else { return "absent" }
        guard app.isFinishedLaunching else { return "launching" }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let seen = list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier, (w[kCGWindowLayer as String] as? Int) == 0 else { return false }
            let b = w[kCGWindowBounds as String] as? [String: CGFloat]
            return (b?["Width"] ?? 0) > 80 && (b?["Height"] ?? 0) > 60
        }
        return seen ? "visible" : "running"
    }

    /// Recheck after asynchronous preparation, immediately before each claim.
    /// Window.current includes live process, per-app AX permission, document
    /// and AX window identity. Paired releases do not run this check.
    func canPost(_ way: DeliveryWay, for d: CoreCommand.Dispatch) -> Bool {
        guard !DesktopSession.unavailable else { return false }
        if let anchor = d.permit?.anchor {
            guard let bound = bindings[d.actionId], bound.source.objectId == anchor.objectId else { return false }
            if way == .returnFocus { return bound.window.app.isActive && bound.window.current() }
            switch d.verb {
            case "type" where way == .key:
                guard let e = bound.element else { return false }
                return bound.sameControl() && Self.sameFocus(e,bound.window.pid) && !AX.protected(e)
            case "press_key":
                guard bound.current() else { return false }
                if let e = bound.element, AX.protected(e) {
                    return ["escape","tab","shift+tab"].contains(d.params["key"] ?? "")
                }
                return true
            case "undo":
                if let id = d.params["actionId"], case .text? = before[id] { return canRestoreField(id) }
                return bound.current()
            case "click" where d.target.kind == "point":
                guard way == .click, let word = visual[d.actionId],
                      word.authorized(label: d.target.label, params: d.params),
                      let read = visualReads[d.actionId], read.id == word.id,
                      bound.current(), read.current(in: bound.window),
                      bound.window.receivesVisualTap(word.center),
                      let proof = read.evidence else { return false }
                return proof.recentForTap(anchor.sample, now: Ledger.now)
            case "click" where way == .drag:
                // Dragging the source can change its own position. Keep the
                // original window and check the intended drop target instead.
                guard bound.window.current(), let end = ends[d.actionId] else { return false }
                if let target = end.element { return bound.window.contains(target) && AX.frame(target) == end.frame }
                return true
            default: return bound.current()
            }
        }
        switch way {
        case .open: return ["open_app","launch_url","undo"].contains(d.verb)
        case .terminate: return ["quit_app","undo"].contains(d.verb)
        case .save: return ["save","undo"].contains(d.verb)
        case .restore, .trash: return ["trash","undo"].contains(d.verb)
        default: return false
        }
    }

    func perform(_ d: CoreCommand.Dispatch, approval: Approval? = nil, reversible: Bool = false) async throws -> Outcome {
        try Task.checkCancellation()
        if Self.semanticVerbs.contains(d.verb) || ["launch_url", "open_app", "quit_app", "arrange_window"].contains(d.verb) {
            guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
        }
        guard approval?.matches() != false else { throw AX.Failure.changed }
        switch d.verb {
        case "read":
            return Outcome(way: "read")
        case "open_app":
            guard let id = d.target.appId, let app = apps[id] else { throw AX.Failure.notFound(d.target.label ?? L("应用", "app")) }
            let wasRunning = Self.running(id) != nil
            let conf = NSWorkspace.OpenConfiguration()
            conf.activates = true
            try await Delivery.open { _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: conf) }
            if wasRunning { return Outcome(detail: L("本来就开着", "Already open")) }
            before[d.actionId] = .launched(id)
            return Outcome(undoKind: "quit_app")
        case "quit_app":
            guard let id = d.target.appId, let app = Self.running(id) else { throw AX.Failure.notFound(d.target.label ?? L("应用", "app")) }
            // 还在启动的应用会漏掉退出请求，等它起来再说。
            for _ in 0..<60 where !app.isFinishedLaunching && !app.isTerminated { try await Task.sleep(for: .milliseconds(50)) }
            try Task.checkCancellation()
            let already = app.isTerminated
            if !already {
                guard try Delivery.post(.terminate, { app.terminate() }) else { throw AX.Failure.refused }
            }
            before[d.actionId] = .quit(id)
            return Outcome(undoKind: apps[id] == nil ? nil : "open_app", way: already ? "there" : "")
        case "launch_url":
            guard let url = URL(string: d.target.ref ?? "") else { throw AX.Failure.refused }
            let conf = NSWorkspace.OpenConfiguration()
            if let id = d.target.appId, let app = apps[id] {
                try await Delivery.open { _ = try await NSWorkspace.shared.open([url], withApplicationAt: app.url, configuration: conf) }
            } else {
                try await Delivery.open { _ = try await NSWorkspace.shared.open(url, configuration: conf) }
            }
            return Outcome()
        case "save":
            guard let path = d.target.ref, let data = payloads.removeValue(forKey: d.actionId),
                  let plan = fileEffects[d.actionId], plan.expected.first?.0.path == path else { throw AX.Failure.refused }
            let intact = await plan.unchanged()
            try Task.checkCancellation()
            guard intact else { throw AX.Failure.changed }
            let url = URL(filePath: path)
            let old: Data?
            do { old = try MaterialFile.read(url, limit: 64_000_000) }
            catch CocoaError.fileReadNoSuchFile { old = nil }
            guard originals.removeValue(forKey: d.actionId) == (old.map(MaterialFile.hash) ?? "absent") else { throw AX.Failure.changed }
            try Delivery.post(.save) { try data.write(to: url, options: old == nil ? [.withoutOverwriting] : [.atomic]) }
            files[d.actionId] = MaterialFile.hash(data)
            before[d.actionId] = old.map { .replaced(url, $0) } ?? .created(url)
            return Outcome(undoKind: "restore_file")
        case "trash":
            guard let plan = fileEffects[d.actionId], !plan.inputs.isEmpty else { throw AX.Failure.refused }
            let intact = await plan.unchanged()
            try Task.checkCancellation()
            guard intact else { throw AX.Failure.changed }
            var moved: [(URL, URL)] = []
            do {
                for file in plan.inputs {
                    let u = file.url
                    guard MaterialFile.hashOnDisk(u.path) == file.sha256 else { throw AX.Failure.changed }
                    var to: NSURL?
                    try Delivery.post(.trash) { try FileManager.default.trashItem(at: u, resultingItemURL: &to) }
                    started.insert(d.actionId)
                    guard let to else { throw AX.Failure.changed }
                    moved.append((u, to as URL))
                }
            } catch {
                for (from, to) in moved.reversed() {
                    // A rollback is another write. Never restart it after a stop.
                    try? Delivery.post(.restore) { try FileManager.default.moveItem(at: to, to: from) }
                }
                throw error
            }
            before[d.actionId] = .trashed(moved)
            return Outcome(undoKind: "restore_file")
        case "undo":
            return try await undo(d)
        case "arrange_window":
            return try await arrange(d)
        case "invoke_menu", "click", "scroll", "type", "press_key":
            return try await semantic(d, approval, reversible:reversible)
        default:
            throw AX.Failure.refused
        }
    }

    /// Verify the exact old target despite changed focus or a different active app.
    func canRestoreField(_ id: String) -> Bool {
        guard case let .text(edit) = before[id], let e = edit.element, edit.initialValue != nil,
              let expected = written[id], edit.sameControl(), !AX.protected(e) else { return false }
        return edit.form?.canRestore(e, expected: expected) != false
            && (AX.attr(e, kAXValueAttribute) as String?)?.utf8.elementsEqual(expected.utf8) == true
    }

    private func undo(_ d: CoreCommand.Dispatch) async throws -> Outcome {
        guard let step = d.params["actionId"], let b = before[step] else { throw AX.Failure.refused }
        switch b {
        case .launched, .quit, .text, .framed: guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
        default: break
        }
        switch b {
        case .launched(let app):
            guard let running = Self.running(app), try Delivery.post(.terminate, { running.terminate() }) else { throw AX.Failure.refused }
        case .quit(let id):
            guard let app = apps[id] else { throw AX.Failure.notFound(L("应用", "app")) }
            try await Delivery.open { _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) }
            back[d.actionId] = { Self.running(id) != nil }
        case .created(let url):
            guard MaterialFile.hashOnDisk(url.path) == files[step] else { throw AX.Failure.changed }
            try Delivery.post(.trash) { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        case .replaced(let url, let data):
            guard MaterialFile.hashOnDisk(url.path) == files[step] else { throw AX.Failure.changed }
            try Delivery.post(.save) { try data.write(to: url, options: .atomic) }
        case .trashed(let pairs):
            guard let plan = fileEffects[d.actionId], plan.expected.count == pairs.count,
                  zip(pairs, plan.expected).allSatisfy({ pair, expected in
                    pair.0 == expected.0 && MaterialFile.hashOnDisk(pair.0.path) == "absent" &&
                        MaterialFile.hashOnDisk(pair.1.path) == expected.1
                  }) else { throw AX.Failure.changed }
            for (from, to) in pairs {
                try Delivery.post(.restore) { try FileManager.default.moveItem(at: to, to: from) }
                started.insert(d.actionId)
            }
        case .framed(let binding, let old):
            let w = binding.window.window
            guard binding.current(), WindowLayout.set(w, old) else { throw AX.Failure.refused }
            back[d.actionId] = { AX.frame(w).map { abs($0.width - old.width) < 24 && abs($0.minX - old.minX) < 24 } ?? false }
        case .text(let edit):
            guard canRestoreField(step), let e = edit.element, let old = edit.initialValue else { throw AX.Failure.changed }
            try await focusField(e, in: edit.window) { self.canRestoreField(step) }
            try Task.checkCancellation()
            guard canRestoreField(step) else { throw AX.Failure.changed }
            guard AX.set(e, kAXValueAttribute as CFString, old as CFString) == .success else { throw AX.Failure.refused }
            back[d.actionId] = {
                edit.sameControl() && !AX.protected(e) && edit.form?.canRestore(e, expected: old) != false
                    && (AX.attr(e, kAXValueAttribute) as String?)?.utf8.elementsEqual(old.utf8) == true
            }
        }
        before.removeValue(forKey: step)
        written.removeValue(forKey: step)
        files.removeValue(forKey: step)
        return Outcome()
    }

    private func semantic(_ d: CoreCommand.Dispatch, _ approval: Approval?, reversible: Bool) async throws -> Outcome {
        guard let app = workingApp, !app.isTerminated else { throw AX.Failure.noWindow }
        guard AX.may(app.bundleIdentifier) else { throw AX.Failure.notTrusted }
        guard let binding = bindings[d.actionId], binding.current(), binding.window.pid == app.processIdentifier,
              d.target.appId == nil || d.target.appId == binding.appKey else { throw AX.Failure.changed }
        let window = binding.window
        let pid = window.pid
        let into = d.target.kind == "element" ? binding.element : nil
        if d.target.kind == "point" {
            // 要不要先问用户，由闸门按这处的字和所在的应用定，到这里已经有结论。
            guard d.verb == "click", let word = visual[d.actionId],
                  word.authorized(label: d.target.label, params: d.params),
                  try await front(window.window, pid) else { throw AX.Failure.changed }
            let due = cue(d.actionId, .press, word.rect, word.text)
            try await arrive(due)
            let (now, frame) = try await WindowWords.sight(window, numbered: true)
            try Task.checkCancellation()
            guard word.present(at: word.center, among: now, window: frame.id,
                               bounds: frame.bounds, masks: frame.exclusions),
                  binding.current(), approval?.matches() != false,
                  frame.evidence?.recentForTap(binding.source.sample, now: Ledger.now) == true
            else { throw AX.Failure.changed }
            visualReads[d.actionId] = frame
            defer { visualReads[d.actionId] = nil }
            guard try await Keys.click(word.center, pid: pid, expecting: word.id, times: 1)
            else { throw AX.Failure.changed }
            return Outcome(way: "ocr", unobservable: true)
        }
        if d.target.kind == "element", into == nil { throw AX.Failure.notFound(d.target.label ?? L("目标", "target")) }
        if let into, !window.contains(into) { throw AX.Failure.changed }
        if d.verb == "type" { return try await type(d, into, window, reversible:reversible) }
        let keyFocus = d.verb == "press_key" ? AX.focused(pid) : nil
        let hit = d.verb == "click" ? into : nil
        if let keyFocus, AX.protected(keyFocus), !["escape", "tab", "shift+tab"].contains(d.params["key"] ?? "") { throw AX.Failure.secret }
        let due: ContinuousClock.Instant? = switch d.verb {
        case "click": cue(d.actionId, .press, binding.displayFrame, d.target.label ?? "")
        case "scroll": cue(d.actionId, .scroll(up: ["up", "left"].contains(d.params["direction"])), ends[d.actionId].map { CGRect(x: $0.point.x - 60, y: $0.point.y - 60, width: 120, height: 120) } ?? (into ?? AX.window(pid)).flatMap(AX.frame), "")
        default: nil
        }
        let selectRow = hit != nil && binding.indexedRow && Self.plain(d)
        let scoped = hit != nil && Self.plain(d) && binding.form == nil
        let role = scoped ? ControlStamp.role(of:binding.identity).flatMap { ClickEffect.supported($0) ? $0 : nil } : nil
        // Some navigation controls still use the window print to suppress
        // an unnecessary fallback. It cannot certify the result of this click.
        if !selectRow, binding.form == nil, role == nil || Self.harmless.contains(role ?? "") {
            prints[d.actionId] = await Scan.baseline(pid, rest: rest?.pid == pid ? rest?.print : nil)
            // 双击多半是打开或播放，控件往往不变，画面上的字才会变。
            if painted == pid || d.verb == "click" && !Self.plain(d), WindowCapture.allowed { sights[d.actionId] = try? await WindowWords.read(window) }
            if painted == pid { gaze.mark(d.actionId, in: window) }
        }
        try await arrive(due)
        guard binding.current(), approval?.matches() != false else { throw AX.Failure.changed }
        if let hit, !window.contains(hit) { throw AX.Failure.changed }
        if let keyFocus, !Self.sameFocus(keyFocus, pid) { throw AX.Failure.changed }
        try Task.checkCancellation()
        switch d.verb {
        case "invoke_menu":
            if let path = d.params["path"] { try AX.press(AX.menu(path: path, pid: pid)) } else { try AX.press(AX.menuItem(d.params["command"] ?? "", pid: pid)) }
        case "click":
            guard let hit else { throw AX.Failure.notFound(d.target.label ?? L("目标", "target")) }
            if let fence = binding.form {
                guard fence.saving, Self.plain(d), fence.sameFocus(), binding.current() else { throw AX.Failure.changed }
                let result = AX.perform(hit, kAXPressAction as CFString)
                guard result == .success || result == .cannotComplete else { throw AX.Failure.refused }
                started.insert(d.actionId)
                return Outcome(way: "draft")
            }
            if let role {
                clicks[d.actionId] = BoundClick(binding,element:hit,role:role,adapter:formAdapter)
            } else {
                aims[d.actionId] = hit
            }
            let was = Self.reached(hit)
            if selectRow {
                // Select exactly this row. A double click can open a document
                // or rename it. Neither is a valid fallback for selection.
                if was { return Outcome(detail: L("本来就在这里", "Already here"), way: "there") }
                let result = AX.set(hit, kAXSelectedAttribute as CFString, kCFBooleanTrue)
                guard result == .success || result == .cannotComplete else { throw AX.Failure.refused }
                started.insert(d.actionId)
                return Outcome(way: "select")
            }
            if Self.drags(d) {
                guard try await front(hit, pid), binding.current(), approval?.matches() != false else { throw AX.Failure.changed }
                guard let point = binding.mousePoint() else { throw AX.Failure.unverifiedPoint }
                return try await drag(d, from: point, pid)
            }
            if Self.right(d) {
                // 控件自己会打开菜单，就不用动鼠标。菜单开着的时候它常常来不及回话，所以超时也算交代下去了。
                if Scan.actions(hit).contains(kAXShowMenuAction) {
                    let said = AX.perform(hit, kAXShowMenuAction as CFString)
                    if said == .success || said == .cannotComplete { return Outcome(way: "menu") }
                }
                guard try await front(hit, pid), binding.current(), approval?.matches() != false else { throw AX.Failure.changed }
                guard let point = binding.mousePoint() else { throw AX.Failure.unverifiedPoint }
                guard Keys.click(point, pid: pid, right: true) else { throw AX.Failure.refused }
                return Outcome(way: "right")
            }
            if let ms = Self.hold(d) {
                // 长按没有语义接口，只能真的按下去。
                guard try await front(hit, pid), binding.current(), approval?.matches() != false else { throw AX.Failure.changed }
                guard let point = binding.mousePoint() else { throw AX.Failure.unverifiedPoint }
                guard try await Keys.click(point, hold: ms, pid: pid) else { throw AX.Failure.refused }
                return Outcome(way: "hold")
            }
            if Self.times(d) == 2 {
                guard try await front(hit, pid), binding.current(), approval?.matches() != false else { throw AX.Failure.changed }
                guard let point = binding.mousePoint() else { throw AX.Failure.unverifiedPoint }
                guard try await Keys.click(point, pid: pid, times: 2) else { throw AX.Failure.refused }
                return Outcome(way: "double")
            }
            let way = try await tap(hit, window, since: prints[d.actionId], was, id: d.actionId, approval: approval)
            return Outcome(detail: was ? L("本来就在这里", "Already here") : nil, way: way,
                           unobservable:clicks[d.actionId]?.unobservable == true)
        case "press_key":
            guard try await Keys.press(d.params["key"] ?? "", hold: Self.hold(d), pid: pid) else { throw AX.Failure.notFound(L("按键 \(d.params["key"] ?? "")", "key \(d.params["key"] ?? "")")) }
        default:
            let way = d.params["direction"] ?? "down", up = way == "up" || way == "left", across = way == "left" || way == "right"
            let end = ends[d.actionId]
            // 说了是哪一块，就只滚那一块；没说就滚窗口里最大的那块。
            let pane = if let into { AX.scroller(around: into, across: across) } else if across || end != nil { nil as AX.Scroller? } else { AX.scroller(pid) }
            if let s = pane, let v: Double = AX.attr(s.bar, kAXValueAttribute) {
                bars[d.actionId] = (s, v, s.place)
                let step = switch d.params["amount"] { case "end": 1.0; case "little": 0.05; default: 0.2 }
                let to = min(1, max(0, v + (up ? -step : step)))
                guard AX.set(s.bar, kAXValueAttribute as CFString, to as CFNumber) == .success else { throw AX.Failure.refused }
            } else {
                // 网页没有可写的滚动条，把滚轮事件投给它自己。
                guard let f = end.map({ CGRect(origin: $0.point, size: .zero) }) ?? (into == nil ? nil : binding.displayFrame) ?? AX.window(pid).flatMap(AX.frame) else { throw AX.Failure.notFound(L("可滚动的区域", "scrollable area")) }
                let lines: Int32 = d.params["amount"] == "end" ? 4000 : d.params["amount"] == "little" ? 4 : 18
                guard Keys.wheel(up ? lines : -lines, across: across, at: CGPoint(x: f.midX, y: f.midY), pid: pid) else { throw AX.Failure.refused }
            }
        }
        return Outcome()
    }

    /// 松手的地方要还在原处，才动手。
    private func drag(_ d: CoreCommand.Dispatch, from a: CGPoint, _ pid: pid_t) async throws -> Outcome {
        guard let end = ends[d.actionId] else { throw AX.Failure.changed }
        if let e = end.element, AX.frame(e) != end.frame { throw AX.Failure.changed }
        try await Hands.rest()
        guard bindings[d.actionId]?.current() == true else { throw AX.Failure.changed }
        _ = cue(d.actionId, .press, CGRect(x: end.point.x - 8, y: end.point.y - 8, width: 16, height: 16), "")
        guard try await Keys.drag(from: a, to: end.point, pid: pid) else { throw AX.Failure.refused }
        return Outcome(way: "drag")
    }

    static func drags(_ d: CoreCommand.Dispatch) -> Bool { d.params["onto_name"] != nil || d.params["to_x"] != nil }
    private static func right(_ d: CoreCommand.Dispatch) -> Bool { d.params["button"] == "right" }
    private static func plain(_ d: CoreCommand.Dispatch) -> Bool { hold(d) == nil && times(d) == 1 && !drags(d) && !right(d) }
    private static func times(_ d: CoreCommand.Dispatch) -> Int { d.params["times"] == "2" ? 2 : 1 }
    private static func hold(_ d: CoreCommand.Dispatch) -> Int? { d.params["hold"].flatMap { Int($0) }.map { min(5000, $0) } }

    /// 只是换个地方看的控件。按两次和按一次结果相同，才谈得上重试。
    private static let harmless: Set<String> = ["AXRow", "AXOutlineRow", "AXCell", "AXRadioButton", "AXTab"]

    /// 点它是为了到达某个状态，而它现在就在那个状态。普通按钮另查可核对的状态。
    private static func reached(_ e: AXUIElement) -> Bool {
        guard let role: String = AX.attr(e, kAXRoleAttribute) else { return false }
        if Scan.editable.contains(role) { return AX.attr(e, kAXFocusedAttribute) ?? false }
        guard harmless.contains(role) else { return false }
        if role == "AXRadioButton" || role == "AXTab" { return (AX.attr(e, kAXValueAttribute) as Int?) == 1 || (AX.attr(e, kAXSelectedAttribute) as Bool?) == true }
        return AX.attr(e, kAXSelectedAttribute) ?? false
    }

    /// 动完手，把前台还给用户刚才在用的应用。
    func giveBack() {
        guard let app = lender else { return }
        lender = nil
        guard !app.isTerminated, !Task.isCancelled, AX.may(app.bundleIdentifier) else { return }
        AX.set(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString,
               kCFBooleanTrue, way:.returnFocus)
    }

    /// 没有键盘焦点的窗口会把第一下点击当成「唤到前面」吞掉，所以先让它接过键盘，等不到就不点。按键没有这个问题。
    private func front(_ e: AXUIElement, _ pid: pid_t) async throws -> Bool {
        if pid == ProcessInfo.processInfo.processIdentifier { return true }
        let app = AXUIElementCreateApplication(pid)
        guard let w = AX.element(e, kAXWindowAttribute) ?? AX.window(pid), onYield?() ?? true else { return false }
        func ready() -> Bool { (AX.attr(app, kAXFrontmostAttribute) ?? false) && (AX.attr(w, kAXMainAttribute) ?? true) }
        if ready() { return true }
        // 用户手正忙着，等他停一下再借前台，用完还回去。
        let other = NSWorkspace.shared.frontmostApplication
        try await Hands.rest()
        if let other, other.processIdentifier != pid, other.processIdentifier != getpid(), Hands.quiet < 4 { lender = other }
        AX.set(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        AX.set(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(20))
            if ready() { return true }
        }
        return false
    }

    /// 返回用了哪种办法。`was`：动手之前就已经在想要的状态了。
    private func tap(_ e: AXUIElement, _ window: Window, since old: Scan.Print?, _ was: Bool, id: String, approval: Approval?) async throws -> String {
        let pid = window.pid
        let role: String = AX.attr(e, kAXRoleAttribute) ?? ""
        func poke() async throws -> Bool {
            guard try await front(e, pid) else { return false }
            try Task.checkCancellation()
            guard let binding = bindings[id], binding.current(), approval?.matches() != false else { throw AX.Failure.changed }
            guard let point = binding.mousePoint() else { throw AX.Failure.unverifiedPoint }
            return Keys.click(point, pid: pid)
        }
        /// 等一小会儿，看界面动没动。
        func stirred() async throws -> Bool {
            guard let old else { return true }
            let end = ContinuousClock.now + .milliseconds(420)
            while ContinuousClock.now < end {
                if await Scan.proven(pid, since: old).0 { return true }
                try await Task.sleep(for: .milliseconds(40))
            }
            return false
        }
        if Scan.editable.contains(role) {
            if was { return "there" }
            let focus = AX.set(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            // A timed-out AX request can still be executing in the target.
            // Verify its effect without sending a second physical event.
            if focus == .cannotComplete { return "focus?" }
            if focus == .apiDisabled || focus == .invalidUIElement { throw AX.Failure.refused }
            for _ in 0..<6 {
                if Self.reached(e) { return "focus" }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard try await poke() else { throw AX.Failure.refused }
            return "point"
        }
        switch AX.perform(e, kAXPressAction as CFString) {
        case .success:
            // 有的应用（多是网页壳）说按下了，其实没反应。界面确实没动、又只是切换去处的，换成真正的点击再来一次。
            // 本来就选着的不再点第二下：访达会当成要改名。
            guard Self.harmless.contains(role), !was else { return "press" }
            started.insert(id)
            if try await stirred() { return "press" }
            return try await poke() ? "press+point" : "press"
        // 按下后弹出对话框时，应用常常来不及回话；做没做成看界面，不看这句回话。
        case .cannotComplete: return "press?"
        case .apiDisabled: throw AX.Failure.notTrusted
        case .invalidUIElement: throw AX.Failure.notFound(L("这个控件（它刚刚消失了）", "the control that just disappeared"))
        default: break
        }
        if Self.harmless.contains(role) {
            let selection = AX.set(e, kAXSelectedAttribute as CFString, kCFBooleanTrue)
            if selection == .cannotComplete { return "select?" }
            if selection == .apiDisabled || selection == .invalidUIElement { throw AX.Failure.refused }
            if selection != .success {
                guard try await poke() else { throw AX.Failure.refused }
                return "point"
            }
            // 收下了「选中」，不等于应用跟着换了内容；没动静就补一次真正的点击。
            if was { return "select" }
            started.insert(id)
            if try await stirred() { return "select" }
            return try await poke() ? "select+point" : "select"
        }
        guard try await poke() else { throw AX.Failure.refused }
        return "point"
    }

    private static func sameFocus(_ e: AXUIElement, _ pid: pid_t) -> Bool {
        guard let current = AX.focused(pid) else { return false }
        if CFEqual(current, e) { return true }
        // 自绘的框，光标落在它里面另一层真正的输入框上。位置套着，就是同一处。
        guard let role: String = AX.attr(current, kAXRoleAttribute), Scan.editable.contains(role),
              let mine: String = AX.attr(e, kAXRoleAttribute), Scan.editable.contains(mine),
              let inner = AX.frame(current), let outer = AX.frame(e), inner.isUsable else { return false }
        return outer.insetBy(dx: -4, dy: -4).contains(inner) && inner.width > outer.width * 0.5
    }

    /// WebKit may report success when setting an unfocused field yet send
    /// the DOM input event to the previous editor. Use the same focus barrier
    /// for edits and restoration, including an empty string. Focusing can run
    /// page handlers, so revalidate identity, security and value afterwards.
    /// 只在明确不支持聚焦时尝试点进去，仍须读回焦点。
    private func focusField(_ e: AXUIElement, in window: Window, tapping binding: Binding? = nil, valid: () -> Bool) async throws {
        func focused() -> Bool {
            Self.sameFocus(e, window.pid) || AX.attr(e, kAXFocusedAttribute) as Bool? == true
        }
        guard !focused() else { return }
        try Task.checkCancellation()
        let result = Self.reply(AX.set(e, kAXFocusedAttribute as CFString, kCFBooleanTrue))
        guard result != .denied else { throw AX.Failure.refused }
        for _ in 0..<8 where !focused() {
            try await Task.sleep(for: .milliseconds(12))
        }
        if !focused(), result == .unsupported, let binding {
            guard try await front(e, window.pid), valid(), !AX.protected(e) else { throw AX.Failure.changed }
            try Task.checkCancellation()
            guard let point = binding.mousePoint() else { throw AX.Failure.unverifiedPoint }
            guard Keys.click(point, pid: window.pid) else { throw AX.Failure.refused }
            for _ in 0..<25 where !focused() {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        guard focused(), valid(), !AX.protected(e) else { throw AX.Failure.changed }
    }

    private static func reply(_ result: AXError) -> FieldWrite.Reply {
        switch result {
        case .success: .accepted
        case .cannotComplete, .failure: .pending
        case .attributeUnsupported, .notImplemented: .unsupported
        default: .denied
        }
    }

    private func type(_ d: CoreCommand.Dispatch, _ into: AXUIElement?, _ window: Window, reversible: Bool) async throws -> Outcome {
        let pid = window.pid
        guard let e = into ?? AX.focused(pid), window.contains(e) else { throw AX.Failure.notFound(L("输入框", "text field")) }
        guard !AX.protected(e) else { throw AX.Failure.secret }
        guard let role: String = AX.attr(e, kAXRoleAttribute), Scan.editable.contains(role),
              let old: String = AX.attr(e, kAXValueAttribute) else { throw AX.Failure.notFound(L("可编辑的输入框", "editable text field")) }
        let text = d.params["text"] ?? "", replace = d.params["replace"] == "true"
        let fence = bindings[d.actionId]?.form
        guard fence?.permits(text: text, replacing: replace) != false else { throw AX.Failure.refused }
        if replace && text.utf8.elementsEqual(old.utf8) { typed[d.actionId] = (e, old, text); return Outcome(detail: L("内容已一致", "Already up to date"), way: "there") }
        try await arrive(cue(d.actionId, .type, bindings[d.actionId]?.displayFrame, "", reversible:reversible && (replace || old.isEmpty || Self.sameFocus(e, pid))))
        guard let binding = bindings[d.actionId], binding.current(), !AX.protected(e),
              fence?.sameFocus() != false, binding.initialValue?.utf8.elementsEqual(old.utf8) == true,
              into != nil || Self.sameFocus(e, pid) else { throw AX.Failure.changed }
        if into != nil {
            try await focusField(e, in: window, tapping: fence == nil ? binding : nil) { binding.current() }
        }
        try Task.checkCancellation()
        guard fence == nil || (binding.current() && Self.sameFocus(e, pid) && !AX.protected(e)) else { throw AX.Failure.changed }
        let wanted = replace ? text : Self.inserted(text, into: old, at: e)
        before[d.actionId] = .text(binding)
        typed[d.actionId] = (e, old, wanted)
        let decision = try FieldWrite.choose(replace: replace, wholeKnown: wanted != nil, guarded: fence != nil) { method in
            try Task.checkCancellation()
            guard binding.current(), !AX.protected(e), Self.sameFocus(e, pid) else { throw AX.Failure.changed }
            switch method {
            case .insertion:
                return Self.reply(AX.set(e, kAXSelectedTextAttribute as CFString, text as CFString))
            case .value:
                guard let wanted else { return .denied }
                return Self.reply(AX.set(e, kAXValueAttribute as CFString, wanted as CFString))
            }
        }
        switch decision {
        case .observe(let method):
            return Outcome(undoKind: "restore_text", way: !replace && method == .value ? "ax-whole" : "ax")
        case .pending: return Outcome(undoKind: "restore_text", way: "ax?")
        case .stop: throw AX.Failure.refused
        case .keys: break
        }
        guard binding.current(), Self.sameFocus(e, pid), !AX.protected(e),
              onYield?() ?? true, binding.current(), Self.sameFocus(e, pid) else { throw AX.Failure.changed }
        if replace {
            guard Keys.press("cmd+a", pid: pid) else { throw AX.Failure.refused }
            // Do not append text to the wrong selection if Select All was ignored.
            var ready = false
            for _ in 0..<8 {
                try Task.checkCancellation()
                if let range = AX.selection(e), range.location == 0, range.length == old.utf16.count { ready = true; break }
                try await Task.sleep(for: .milliseconds(12))
            }
            guard ready, binding.current(), Self.sameFocus(e, pid) else { throw AX.Failure.changed }
        }
        try await Keys.type(text, pid: pid) {
            window.current() && Self.sameFocus(e, pid) && !AX.protected(e)
        }
        return Outcome(undoKind: "restore_text", way: "keys")
    }

    private func wrote(_ d: CoreCommand.Dispatch) -> Bool {
        guard let t = typed[d.actionId], bindings[d.actionId]?.sameControl() == true, !AX.protected(t.into),
              let now: String = AX.attr(t.into, kAXValueAttribute) else { return false }
        // Some web editors don't expose a selection range. The edit still has to be a
        // single insertion of exactly the requested text, preserving every other character.
        let match: Bool
        if let fence = bindings[d.actionId]?.form, !fence.verified() { return false }
        if let wanted = t.expected { match = now.utf8.elementsEqual(wanted.utf8) }
        else if let text = d.params["text"] { match = EditEvidence.inserted(text, into: t.old, result: now) }
        else { match = false }
        if match, before[d.actionId] != nil { written[d.actionId] = now }
        return match
    }

    /// 读回派发声明要核验的每个对象的真实状态。
    func evidence(for d: CoreCommand.Dispatch) async -> [String: String] {
        if let plan = fileEffects[d.actionId] { return await plan.observe() }
        var out: [String: String] = [:]
        for id in EffectID.all(in: d.expectedEffect) {
            if id == "document", d.verb == "launch_url" {
                if let expected = d.target.ref, let actual = Self.browserDocument(d.target.appId),
                   CompletionGoal.matchesURL(expected, actual) { out[id] = "matched" }
            } else if id.hasPrefix("app:") {
                out[id] = Self.state(ofApp: String(id.dropFirst(4)))
            } else if id.hasPrefix("ui:"), let pid = pid_t(id.dropFirst(3)) {
                if let binding = bindings[d.actionId], let form = binding.form, form.saving {
                    out[id] = binding.sameControl() && form.verified() ? "changed" : "same"
                } else if let result = clicks[d.actionId] {
                    out[id] = bindings[d.actionId].map { result.matches($0) } == true ? "changed" : "same"
                } else if let binding = bindings[d.actionId], binding.indexedRow, d.verb == "click", Self.plain(d) {
                    // A repaint anywhere else cannot prove a row selection.
                    out[id] = binding.sameControl() && binding.element.map(Self.reached) == true ? "changed" : "same"
                } else if let was = bars[d.actionId] {
                    let now: Double? = AX.attr(was.pane.bar, kAXValueAttribute)
                    if !was.place.isEmpty, case let at = was.pane.place, at.count == was.place.count {
                        out[id] = AX.Scroller.moved(was.place, at) ? "changed" : "same"
                        continue
                    }
                    out[id] = now.map { $0 != was.value ? "changed" : "same" }
                } else if let old = prints[d.actionId] {
                    let (yes, now) = await Scan.proven(pid, since: old)
                    var moved = yes || aims[d.actionId].map(Self.reached) == true
                    // 一直看着的画面最灵：换了图标、亮了一格都看得出，本来就在动的歌词和进度条不算。
                    if !moved { moved = gaze.effect(d.actionId, aimed: visual[d.actionId]?.rect ?? bindings[d.actionId]?.displayFrame) != nil }
                    if !moved, let seen = sights[d.actionId], let window = bindings[d.actionId]?.window { moved = await differs(window, from: seen, id: d.actionId) }
                    out[id] = moved ? "changed" : "same"
                    rest = (pid, now)
                }
            } else if id.hasPrefix("back:") {
                out[id] = back[d.actionId]?() == true ? "yes" : "no"
            } else if id.hasPrefix("text:") {
                out[id] = wrote(d) ? "present" : "missing"
            }
        }
        return out
    }

    /// 控件树里什么都没有的应用，点完以后只能再看一眼画面上的字变没变。
    /// 播放进度这类自己会跳的数字不算。
    private func differs(_ window: Window, from old: [WindowWords.Word], id: String) async -> Bool {
        guard glances[id].map({ $0.duration(to: .now) > .milliseconds(350) }) ?? true else { return false }
        glances[id] = .now
        guard window.app.isTerminated == false, let now = try? await WindowWords.read(window) else { return false }
        return WindowWords.changed(from: old, to: now)
    }

    func releaseChecks(_ id: String, committed: Bool) {
        if let cue = pendingCue, cue.action == id {
            pendingCue = nil
            onCueResult?(cue.ticket,committed)
        }
        back[id] = nil
        prints[id] = nil
        bars[id] = nil
        aims[id] = nil
        clicks[id] = nil
        typed[id] = nil
        started.remove(id)
        bindings[id] = nil
        visual[id] = nil
        ends[id] = nil
        visualReads[id] = nil
        sights[id] = nil
        gaze.drop(id)
        glances[id] = nil
        fileEffects[id] = nil
        originals[id] = nil
        payloads[id] = nil
        if !committed { before[id] = nil; files[id] = nil; written[id] = nil }
    }

    func forget() {
        cancelCue()
        rest = nil
        started.removeAll()
        clicks.removeAll()
        fileEffects.removeAll()
        bindings.removeAll()
        visual.removeAll()
        ends.removeAll()
        visualReads.removeAll()
        sights.removeAll()
        glances.removeAll()
        painted = nil
        gaze.close()
        (written, files, originals, payloads) = ([:], [:], [:], [:])
        back = [:]; (before, prints, bars, aims, typed, frames) = ([:], [:], [:], [:], [:], [:])
    }
}

/// 效果谓词的拼装与对象提取。求值只在核心进行。
enum EffectID {
    static func equals(_ pairs: [(String, String)]) -> String {
        pairs.map { "element_value(\"\($0.0)\") == \"\($0.1)\"" }.joined(separator: " && ")
    }

    static func pairs(in effect: String) -> [(String, String)] {
        effect.components(separatedBy: " && ").compactMap { part in
            let q = part.components(separatedBy: "\"")
            return q.count >= 4 ? (q[1], q[3]) : nil
        }
    }

    static func all(in effect: String) -> [String] { pairs(in: effect).map(\.0) }
}
