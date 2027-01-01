import AppKit
import FuYaoKit
import SwiftUI

/// 菜单栏里的扶摇。点开先看到它现在在做什么，再是几件常用的事，一样的图标、一样的间距。
@MainActor
final class StatusMenu: NSObject {
    private let engine: TaskEngine
    private let anchor = MenuAnchor()
    private(set) var item: NSStatusItem?
    var summon: @MainActor () -> Void = {}
    var fresh: @MainActor () -> Void = {}
    var settings: @MainActor () -> Void = {}
    var halt: @MainActor () -> Void = {}

    init(_ engine: TaskEngine) { self.engine = engine }

    func install() {
        let i = item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        i.button?.image = Petal.menuBar()
        i.button?.target = self
        i.button?.action = #selector(toggle)
        i.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        i.button?.setAccessibilityLabel(L("扶摇", "FuYao"))
        item = i
    }

    @objc private func toggle() {
        if anchor.isOpen { anchor.close() } else { open(from: item?.button) }
    }

    func open(from view: NSView?) {
        anchor.view = view
        let busy = engine.busy || engine.confirmation != nil || engine.consent != nil
        var list: [MenuItem] = []
        if busy { list.append(.init(id: "stop", title: L("停下来", "Stop"), icon: "stop.fill", key: "Esc Esc", action: halt)) }
        list.append(.init(id: "show", title: L("打开扶摇", "Open FuYao"), icon: "text.cursor", key: Prefs.shared.summon.title, action: summon))
        list.append(.init(id: "mic", title: engine.micActive ? L("关闭麦克风", "Turn off microphone") : L("用语音说", "Start voice"), icon: engine.micActive ? "mic.slash" : "mic") { [engine, summon] in
            if !engine.micActive { summon() }
            engine.toggleMic()
        })
        if engine.standing { list.append(.init(id: "sleep", title: L("不再待命", "Stop standing by"), icon: "mic.slash") { [engine] in engine.muteMic() }) }
        list.append(.init(id: "new", title: L("新对话", "New conversation"), icon: "square.and.pencil", action: fresh))
        if engine.drawing { list.append(.init(id: "erase", title: L("擦掉屏幕上的画", "Erase the drawing"), icon: "eraser") { [engine] in engine.eraseDrawing() }) }
        list.append(.init(id: "settings", title: L("设置", "Settings"), icon: "gearshape", apart: true, action: settings))
        list.append(.init(id: "quit", title: L("退出扶摇", "Quit FuYao"), icon: "power") { NSApp.terminate(nil) })
        item?.button?.highlight(true)
        let shown = anchor.open(list, title: L("扶摇菜单", "FuYao menu"), still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                header: AnyView(StatusHead(engine: engine)), headroom: 62, least: 252, leading: true) { [weak self] in self?.item?.button?.highlight(false) }
        if !shown { item?.button?.highlight(false) }
    }
    #if FUYAO_DEV
    func close() { anchor.close() }
    #endif
}

private struct StatusHead: View {
    let engine: TaskEngine

    private var line: String {
        if engine.confirmation != nil || engine.consent != nil || engine.question != nil { return L("在等你拿主意", "Waiting for you") }
        if engine.busy || engine.micActive { return engine.liveCaption }
        if engine.standing { return L("说「扶摇」就能叫它", "Say “FuYao” to start") }
        return engine.models.active?.short ?? L("仅本机指令", "Local commands only")
    }

    var body: some View {
        HStack(spacing: 12) {
            Bloom(mood: engine.busy ? .at(2, busy: true) : .rest).frame(width: 29, height: 25)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("扶摇", "FuYao")).font(.system(size: 14, weight: .semibold))
                Text(line).font(.system(size: 12)).foregroundStyle(Ink.quiet).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 17).padding(.top, 12)
        .accessibilityElement(children: .combine)
    }
}
