#if DEBUG || FUYAO_DEV
import AppKit

/// 练习窗口：测试和走查用的一块真实界面，有输入框、密码框、列表、菜单、一直在跳的时钟和一个按了没反应的按钮。
/// 应用读写自己的窗口不需要系统授权，走的仍是同一套辅助功能接口。发布构建不含这段代码。
@MainActor
public final class Rehearsal: NSObject, NSTableViewDataSource {
    public let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 560, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
    let heading = NSTextField(), secret = NSSecureTextField(), body = NSTextView()
    let status = NSTextField(labelWithString: "草稿"), clock = NSTextField(labelWithString: "0")
    let stubborn = Stubborn()
    let table = NSTableView()
    public private(set) var sent = 0
    private var ticker: Timer?

    override public init() {
        super.init()
        window.title = "留言板"
        window.isReleasedWhenClosed = false
        func place(_ v: NSView, _ r: NSRect) { v.frame = r; window.contentView!.addSubview(v) }
        status.setAccessibilityIdentifier(CompletionBinding.receiptID)
        heading.setAccessibilityLabel("标题")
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
            place(NSButton(title: t, target: self, action: a), NSRect(x: 20 + i * 100, y: 20, width: 90, height: 30))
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
        heading.stringValue == title && status.stringValue == "已存：\(title)"
            && body.string.isEmpty && secret.stringValue.isEmpty
    }

    @objc private func save() { status.stringValue = "已存：\(heading.stringValue)" }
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
    public static func take(_ e: TaskEngine, pid: pid_t) { e.actuator.workingApp = NSRunningApplication(processIdentifier: pid) }

    /// 让引擎把这个窗口当作正在操作的应用。
    public func take(_ e: TaskEngine) {
        AX.rehearsing = true
        e.actuator.workingApp = .current
    }
}
#endif
