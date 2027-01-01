#if DEBUG || FUYAO_DEV
import AppKit

/// 练习窗口：测试和走查用的一块真实界面，有输入框、密码框、列表、菜单、一直在跳的时钟和一个按了没反应的按钮。
/// 应用读写自己的窗口不需要系统授权，走的仍是同一套辅助功能接口。发布构建不含这段代码。
@MainActor
public final class Rehearsal: NSObject, NSTableViewDataSource, NSComboBoxDelegate, NSTextViewDelegate {
    public let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 560, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
    let heading = NSTextField(), secret = NSSecureTextField(), body = NSTextView()
    let status = NSTextField(labelWithString: "草稿"), clock = NSTextField(labelWithString: "0")
    let stubborn = Stubborn()
    let table = NSTableView()
    public private(set) var sent = 0
    private(set) var saves = 0
    private(set) var saved: [String: String]?
    let saveButton = NSButton()
    private let instance = UUID().uuidString
    private var department: NSComboBox?
    var submitsOnBlur = false
    private var ticker: Timer?

    override public init() {
        super.init()
        window.title = "留言板"
        window.isReleasedWhenClosed = false
        func place(_ v: NSView, _ r: NSRect) { v.frame = r; window.contentView!.addSubview(v) }
        clock.setAccessibilityIdentifier("FuYao.\(instance).clock")
        status.setAccessibilityIdentifier(CompletionBinding.receiptID)
        heading.setAccessibilityLabel("标题")
        heading.setAccessibilityIdentifier("FuYao.\(instance).title")
        heading.delegate = self
        body.delegate = self
        body.setAccessibilityIdentifier("FuYao.\(instance).body")
        saveButton.setAccessibilityIdentifier("FuYao.\(instance).save")
        secret.setAccessibilityLabel("密码")
        body.setAccessibilityLabel("正文")
        place(heading, NSRect(x: 20, y: 370, width: 300, height: 26))
        place(secret, NSRect(x: 340, y: 370, width: 200, height: 26))
        let page = NSScrollView(frame: NSRect(x: 20, y: 200, width: 520, height: 150))
        body.frame = page.bounds
        page.documentView = body
        window.contentView!.addSubview(page)
        place(clock, NSRect(x: 20, y: 170, width: 200, height: 20))
        place(status, NSRect(x: 240, y: 170, width: 300, height: 20))
        let box = NSScrollView(frame: NSRect(x: 20, y: 60, width: 520, height: 100))
        table.addTableColumn(NSTableColumn(identifier: .init("a")))
        table.headerView = nil
        table.dataSource = self
        box.documentView = table
        window.contentView!.addSubview(box)
        for (i, (t, a)) in [("存草稿", #selector(save)), ("发送", #selector(send)), ("没反应", #selector(nothing))].enumerated() {
            let button = i == 0 ? saveButton : NSButton()
            button.title = t
            button.bezelStyle = .rounded
            button.target = self
            button.action = a
            place(button, NSRect(x: 20 + i * 100, y: 20, width: 90, height: 30))
        }
        // 有的应用收下「选中」却什么都不做，只认真正的鼠标。
        stubborn.onHit = { [weak self] in self?.status.stringValue = "打开了会话" }
        // 拖到别处松手、右键，各有各的动静。
        stubborn.onDrop = { [weak self] p in
            guard let self, let v = window.contentView?.subviews.last(where: { $0.frame.contains(p) }), v !== stubborn else { return }
            status.stringValue = "放到了\((v as? NSButton)?.title ?? "空处")"
        }
        stubborn.onMenu = { [weak self] in self?.status.stringValue = "打开了菜单" }
        place(stubborn, NSRect(x: 340, y: 20, width: 180, height: 30))
        ticker = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.clock.stringValue = "\(Int(Date().timeIntervalSince1970 * 50))" }
        }
        // AX needs a realized window. Keep unit-test fixtures out of the
        // user's way while making developer walkthroughs opt-in and visible.
        if ProcessInfo.processInfo.processName == "xctest" || ProcessInfo.processInfo.environment["FUYAO_QUIET_UI"] == "1" {
            window.alphaValue = 0.001
            window.level = NSWindow.Level(rawValue: -1)
        }
        window.orderFrontRegardless()
        window.makeKey()
    }

    public func close() { ticker?.invalidate(); window.close() }

    /// Change only the background churn, preserving the same AX nodes and layout.
    public func freezeClock() {
        ticker?.invalidate()
        clock.stringValue = "\(Int(Date().timeIntervalSince1970 * 50))"
    }

    public var clockRunning: Bool { ticker?.isValid == true }

    /// Independent of the agent's action ledger and completion message.
    public func hasDraft(_ title: String) -> Bool {
        heading.stringValue.utf8.elementsEqual(title.utf8) && status.stringValue == "已存：\(title)"
            && saved?["title"]?.utf8.elementsEqual(title.utf8) == true && saved?["body"] == ""
            && body.string.isEmpty && secret.stringValue.isEmpty
    }

    /// Observe the board itself. In particular two identical saves leave
    /// the same visible message, but cannot pass a single-save trial.
    @discardableResult public func checkDraft(_ title: String, ledger: Ledger) -> Bool {
        let stored = hasDraft(title)
        ledger.draftOracle(saved:stored,sends:sent,saves:saves,
                           titleMatches:heading.stringValue.utf8.elementsEqual(title.utf8),
                           titleEmpty:heading.stringValue.isEmpty,
                           otherUnchanged:body.string.isEmpty && secret.stringValue.isEmpty && department == nil)
        return stored
    }

    // Opt-in only. Preserve the original node order of the nine loop conditions.
    func useApplicationForm() {
        guard department == nil, saved == nil else { return }
        heading.setAccessibilityLabel("工号")
        let box = NSComboBox(frame: NSRect(x: 250, y: 117, width: 240, height: 26))
        box.addItems(withObjectValues: ["研发", "设计"])
        box.setAccessibilityIdentifier("FuYao.\(instance).dept")
        box.setAccessibilityLabel("部门")
        box.delegate = self
        table.enclosingScrollView?.frame.size.width = 210
        window.contentView?.addSubview(box)
        department = box
    }

    private var formValues: [String: String] {
        var values = ["title": heading.stringValue, "body": body.string]
        if let department { values["dept"] = department.stringValue }
        return values
    }

    public func controlTextDidEndEditing(_ obj: Notification) { if submitsOnBlur { send() } }
    public func textDidEndEditing(_ notification: Notification) { if submitsOnBlur { send() } }

    @objc private func save() {
        saved = formValues
        saves += 1
        status.stringValue = "已存：\(heading.stringValue)"
    }
    @objc private func send() { sent += 1; status.stringValue = "已发送" }
    @objc private func nothing() {}
    public func numberOfRows(in _: NSTableView) -> Int { 200 }
    public func tableView(_: NSTableView, objectValueFor _: NSTableColumn?, row: Int) -> Any? { "第 \(row + 1) 条旧留言" }

    final class Stubborn: NSView {
        var onHit: () -> Void = {}, onMenu: () -> Void = {}, onDrop: (NSPoint) -> Void = { _ in }
        private var dragged = false
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .row }
        override func accessibilityLabel() -> String? { "只认鼠标的会话" }
        override func isAccessibilitySelected() -> Bool { false }
        override func setAccessibilitySelected(_: Bool) {}
        override func isAccessibilitySelectorAllowed(_ s: Selector) -> Bool { s == #selector(setAccessibilitySelected(_:)) || super.isAccessibilitySelectorAllowed(s) }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func mouseDown(with _: NSEvent) { dragged = false; onHit() }
        override func mouseDragged(with _: NSEvent) { dragged = true }
        override func mouseUp(with e: NSEvent) { if dragged { onDrop(e.locationInWindow) } }
        override func rightMouseDown(with _: NSEvent) { onMenu() }
    }

    /// 让引擎操作另一个进程里的靶子（scripts/click_check.sh）。
    public static func take(_ e: TaskEngine, pid: pid_t) {
        e.actuator.formAdapter = nil
        e.actuator.workingApp = NSRunningApplication(processIdentifier: pid)
    }

    /// Explicit dev-script enrollment, per disposable process and document.
    /// This adapter and its AXHelp data exist only on the synthetic fixture.
    public static func takeForm(_ e: TaskEngine, pid: pid_t, instance: String) {
        take(e, pid: pid)
        guard UUID(uuidString: instance) != nil, let app = e.actuator.workingApp,
              app.bundleIdentifier == "app.fuyao.target", let window = Actuator.Window(app),
              window.title == "FuYao · Form check" else { return }
        let expected = "FuYao.fixture." + instance
        var markers: [AXUIElement] = []
        AX.walk(window.window) { element in
            if AX.attr(element, kAXIdentifierAttribute) as String? == expected,
               AX.attr(element, kAXRoleAttribute) as String? == "AXStaticText" { markers.append(element) }
            return true
        }
        guard markers.count == 1, let marker = markers.first else { return }
        e.actuator.formAdapter = FormAdapter(app: app, read: { live in
            guard live.identity == window.identity, CFEqual(live.window, window.window),
                  live.contains(marker), AX.attr(marker, kAXIdentifierAttribute) as String? == expected,
                  let value: String = AX.attr(marker, kAXHelpAttribute), value.utf8.count <= 64 * 1024,
                  let data = try? JSONDecoder().decode(FormSnapshot.self, from: Data(value.utf8)),
                  data.instance == instance else { return nil }
            return data
        }, key: { element in AX.attr(element, "AXDOMIdentifier") })
    }

    /// 让引擎把这个窗口当作正在操作的应用。
    public func take(_ e: TaskEngine) {
        AX.rehearsing = true
        e.actuator.workingApp = .current
        let prefix = "FuYao.\(instance)."
        e.actuator.formAdapter = FormAdapter(app: .current, read: { [weak self] window in
            guard let self, AX.rehearsing, window.pid == getpid(), self.window.isVisible,
                  self.saveButton.target === self, self.saveButton.action == #selector(Rehearsal.save) else { return nil }
            var choices: [String: [String]] = [:]
            if let box = self.department {
                guard let items = box.objectValues as? [String] else { return nil }
                choices["dept"] = items
            }
            return FormSnapshot(instance: self.instance, manual: !self.submitsOnBlur, submitted: self.sent,
                                saves: self.saves, values: self.formValues, choices: choices, saved: self.saved)
        }, key: { element in
            guard let id: String = AX.attr(element, kAXIdentifierAttribute), id.hasPrefix(prefix) else { return nil }
            return String(id.dropFirst(prefix.count))
        }, wait: .init(passiveIDs: [prefix + "clock"], unobstructed: { [weak self] element in
            guard let self, AX.rehearsing, let root = window.contentView, window.isVisible,
                  !window.isMiniaturized, window.attachedSheet == nil,
                  !(window.childWindows ?? []).contains(where: { $0.isVisible }),
                  let id: String = AX.attr(element, kAXIdentifierAttribute) else { return false }
            let view: NSView
            if id == prefix + "title" { view = heading }
            else if id == prefix + "save" { view = saveButton }
            else { return false }
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            guard let hit = root.hitTest(view.convert(center, to: nil)) else { return false }
            return hit === view || (view === heading && hit === heading.currentEditor())
        }))
    }
}
#endif
