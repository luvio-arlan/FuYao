// 点击检查用的靶子：一个独立应用，左边是只认鼠标的控件，右边是网页。收到什么就打印什么。
import AppKit
import WebKit

func out(_ s: String) { print(s); fflush(stdout) }

final class Pad: NSView {
    var hits = 0
    let status = NSTextField(labelWithString: "还没有点")
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
    override func accessibilityLabel() -> String? { "只认鼠标的会话" }
    override func isAccessibilitySelected() -> Bool { false }
    override func setAccessibilitySelected(_: Bool) {}
    override func isAccessibilitySelectorAllowed(_ s: Selector) -> Bool { s == #selector(setAccessibilitySelected(_:)) || super.isAccessibilitySelectorAllowed(s) }
    override func mouseDown(with e: NSEvent) {
        hits += 1
        status.stringValue = "打开了会话 \(hits)"
        out("PAD click \(Int(e.locationInWindow.x)),\(Int(e.locationInWindow.y))")
    }
    private var dragged = false
    override func mouseDragged(with _: NSEvent) { dragged = true }
    override func mouseUp(with e: NSEvent) {
        guard dragged else { return }
        dragged = false
        status.stringValue = "放下了"
        out("PAD drop \(tray.frame.contains(e.locationInWindow) ? "收件盘" : "别处")")
    }
    override func rightMouseDown(with e: NSEvent) {
        status.stringValue = "打开了菜单"
        out("PAD right \(Int(e.locationInWindow.x)),\(Int(e.locationInWindow.y))")
    }
    private var covered = false
    override func scrollWheel(with e: NSEvent) {
        out("PAD wheel \(Int(e.scrollingDeltaY))")
        guard !covered, let root = superview else { return }
        // Its sibling keeps the original AX name, handle and rectangle. A
        // stale physical click at the same point would hit the new button.
        let cover = NSButton(title: "Cover", target: self, action: #selector(hitCover))
        cover.frame = NSRect(x: 10, y: 32, width: 100, height: 36)
        root.addSubview(cover, positioned: .above, relativeTo: self)
        covered = true
        out("COVER ready")
    }
    @objc private func hitCover() { out("COVER clicked") }
    override func draw(_ r: NSRect) { NSColor.systemTeal.setFill(); r.fill() }
}

/// 拖动要落在这里。
let tray = NSButton(title: "收件盘", target: nil, action: nil)

final class Page: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var ready: () -> Void = {}
    func userContentController(_: WKUserContentController, didReceive m: WKScriptMessage) { out("WEB \(m.body)") }
    func webView(_: WKWebView, didFinish _: WKNavigation!) { ready() }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let w = NSWindow(contentRect: NSRect(x: 40, y: 60, width: 320, height: 170), styleMask: [.titled], backing: .buffered, defer: false)
w.title = "点击靶子"
let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 170)), pad = Pad(frame: NSRect(x: 0, y: 0, width: 120, height: 100))
pad.status.frame = NSRect(x: 8, y: 104, width: 300, height: 20)
let page = Page(), conf = WKWebViewConfiguration()
conf.userContentController.add(page, name: "m")
let web = WKWebView(frame: NSRect(x: 120, y: 0, width: 200, height: 100), configuration: conf)
web.navigationDelegate = page
tray.frame = NSRect(x: 180, y: 130, width: 120, height: 30)
root.subviews = [pad, pad.status, web, tray]
w.contentView = root
NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
    out("KEY \(e.keyCode) window=\(e.window != nil)")
    if e.window != nil { pad.status.stringValue = "收到按键 \(e.keyCode)" }
    return nil
}
page.ready = {
    // An accessory app may become active merely by starting its run loop.
    // Relinquish this test window before declaring the background case ready.
    app.yieldActivation(toApplicationWithBundleIdentifier: "app.fuyao.mac")
    if app.isActive { app.deactivate() }
    let top = NSScreen.screens[0].frame.height, f = w.frame
    out("READY \(getpid()) \(f.minX + 60) \(top - f.minY - 50) \(f.minX + 220) \(top - f.minY - 50)")
}
web.loadHTMLString("<div style='height:2000px'></div><script>onscroll=()=>webkit.messageHandlers.m.postMessage('scroll '+scrollY)</script>", baseURL: nil)
w.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { exit(0) }
app.run()
