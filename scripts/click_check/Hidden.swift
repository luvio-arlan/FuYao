// 自绘应用的靶子：搜索框和按钮画在窗口里，却不挂进控件树，只有按位置问才答得出来。QQ 音乐就是这样。
import AppKit

func out(_ s: String) { print(s); fflush(stdout) }

final class Shell: NSView {
    let field = NSTextField(frame: NSRect(x: 20, y: 150, width: 260, height: 28))
    let button = NSButton(title: "播放全部", target: nil, action: nil)
    let status = NSTextField(labelWithString: "还没有播放")

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .unknown }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityHitTest(_ p: NSPoint) -> Any? {
        for v in [field, button] where v.accessibilityFrame().contains(p) { return v.accessibilityHitTest(p) }
        return self
    }

    @objc func search() {
        out("SEARCH \(field.stringValue)")
        status.stringValue = "找到了 \(field.stringValue) 的歌"
    }
    @objc func play() {
        out("PLAY \(field.stringValue)")
        status.stringValue = "正在播放 \(field.stringValue)"
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let w = NSWindow(contentRect: NSRect(x: 40, y: 60, width: 420, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
w.title = "自绘播放器"
let root = Shell(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
root.field.placeholderString = "搜索音乐"
root.field.font = .systemFont(ofSize: 16)
(root.field.target, root.field.action) = (root, #selector(Shell.search))
root.button.frame = NSRect(x: 20, y: 90, width: 120, height: 32)
root.button.font = .systemFont(ofSize: 16)
(root.button.target, root.button.action) = (root, #selector(Shell.play))
root.status.frame = NSRect(x: 20, y: 30, width: 360, height: 30)
root.status.font = .systemFont(ofSize: 20)
root.subviews = [root.field, root.button, root.status]
w.contentView = root
w.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { out("READY \(getpid())") }
DispatchQueue.main.asyncAfter(deadline: .now() + 40) { exit(0) }
app.run()
