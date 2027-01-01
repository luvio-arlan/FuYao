import AppKit
import AVFoundation
import FuYaoKit
import SwiftUI

extension Notification.Name {
    static let fuyaoAccessChanged = Notification.Name("app.fuyao.accessChanged")
}

/// 要用户亲手点头的两项。操作应用可以只要某一个；没指名，就由用户在系统的弹窗里挑。
enum Grant {
    case control(TaskEngine.Access?), screen

    var pane: String { if case .screen = self { "Privacy_ScreenCapture" } else { "Privacy_Accessibility" } }

    /// 系统设置里那一页的名字，每个版本都不一样，写错了用户就找不到。
    var title: String {
        if case .screen = self { return L("录屏与系统录音", "Screen & System Audio Recording") }
        if #available(macOS 27.3, *) { return L("系统与 App 保护覆盖", "System & App Protection Overrides") }
        if #available(macOS 27.0, *) { return L("设备控制和数据访问", "Device Control & Data Access") }
        return L("辅助功能", "Accessibility")
    }

    @MainActor var given: Bool {
        switch self {
        case .control(let a): a.map { AX.may($0.id) } ?? AX.trusted
        case .screen: CGPreflightScreenCaptureAccess()
        }
    }

    /// 列表里没有开关，加进去就算数。
    var listed: Bool { if case .control = self { AX.perApp } else { false } }

    @MainActor func ask() {
        switch self {
        case .control(let a): AX.ask(a?.id)
        case .screen:
            // CGPreflightScreenCaptureAccess is silent. Only the very first explicit
            // setup action should ever produce a macOS prompt in this installation.
            guard !CGPreflightScreenCaptureAccess(), !Prefs.store.bool(forKey: "requestedScreen") else { return }
            Prefs.store.set(true, forKey: "requestedScreen")
            CGRequestScreenCaptureAccess()
        }
    }
}

/// 授权引导。先请系统当面问；没弹出来，再带用户去系统设置，旁边跟着一小块，把扶摇的图标拖进列表就行。
/// 不指望系统自动把应用登记进列表：没有正式签名的应用经常不出现。
@MainActor
final class AccessGuide {
    static let shared = AccessGuide()
    /// 开始时让主面板让开，结束后再回来。
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    private var window: NSPanel?
    private let state = GuideState()
    private var watch: Task<Void, Never>?
    /// 「一次设置齐」里还没轮到的。
    private var rest: [Grant] = []
    var number: Int { window?.windowNumber ?? 0 }

    static func openPane(_ name: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(name)")!) }

    /// 没问过就由系统当面问；拒绝过的，只能到系统设置里改。
    static func microphone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { NotificationCenter.default.post(name: .fuyaoAccessChanged, object: nil) }
            }
        } else { openPane("Privacy_Microphone") }
    }

    /// 麦克风、操作应用、录屏，一样接一样走完。已经给过的直接跳过，中途关掉就停在那里。
    func everything() {
        guard window == nil, rest.isEmpty else { return }
        Task {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                NotificationCenter.default.post(name: .fuyaoAccessChanged, object: nil)
            }
            rest = [Grant.control(nil), .screen].filter { !$0.given }
            if rest.isEmpty {
                if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { Self.openPane("Privacy_Microphone") }
                return
            }
            begin(rest.removeFirst())
        }
    }

    func begin(_ g: Grant) {
        guard !g.given, window == nil else { return }
        onBegin()
        show(g)
        g.ask()
        // 旧系统的弹窗只会把人带去系统设置，不如直接打开。
        if !g.listed { lead(g) }
    }

    /// 翻到该去的那一页。系统设置本来就开着、停在别的页时，也要翻过去。
    func lead(_ g: Grant) {
        state.led = true
        Self.openPane(g.pane)
    }

    func show(_ g: Grant) {
        close()
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 158), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .floating
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = PanelHost(rootView: GuideCard(grant: g, state: state, close: { [weak self] in self?.finish(given: false) }))
        window = w
        state.led = false
        place(nil)
        w.orderFrontRegardless()
        watch = Task { [weak self] in
            var seen = false, gone = 0
            // 同一个应用，系统只当面问一次；重新打包过、或者拒绝过，就不会再弹。等不到弹窗就直接去系统设置。
            var asked = false, quiet = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                if g.given { return self.finish(given: true) }
                let f = Self.settingsFrame()
                guard self.state.led else {
                    if Self.prompting { (asked, quiet) = (true, 0) } else { quiet += 1 }
                    // 弹窗来过又没了，也没给许可：用户不想给，不追着问。选应用那一步可能转到系统设置里，那就继续等。
                    if asked, quiet > 6, f == nil { return self.finish() }
                    if !asked, quiet == 8 { self.lead(g) }
                    continue
                }
                if f != nil { (seen, gone) = (true, 0) } else if seen { gone += 1 }
                // 用户关掉了系统设置，引导也就没用了。
                if gone > 6 { return self.finish() }
                self.place(f)
            }
        }
    }

    private func finish(given: Bool = false) {
        close()
        NotificationCenter.default.post(name: .fuyaoAccessChanged, object: nil)
        if given, let next = rest.first(where: { !$0.given }) {
            rest = []
            return begin(next)
        }
        rest = []
        onEnd()
    }

    private func close() {
        watch?.cancel()
        window?.close()
        (watch, window) = (nil, nil)
    }

    /// 贴着系统设置的下沿；下面没地方就压在它底部。
    private func place(_ f: CGRect?) {
        guard let w = window, let v = NSScreen.main?.visibleFrame else { return }
        guard let f else { return w.setFrameOrigin(NSPoint(x: v.midX - w.frame.width / 2, y: v.minY + 40)) }
        let home = NSScreen.screens.first { $0.frame.intersects(f) }?.visibleFrame ?? v
        let o = NSPoint(x: f.midX - w.frame.width / 2, y: max(home.minY + 8, f.minY - w.frame.height + 6))
        if o != w.frame.origin { w.setFrameOrigin(o) }
    }

    /// 系统的询问弹窗正开着。
    private static var prompting: Bool {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .contains { $0[kCGWindowOwnerName as String] as? String == "universalAccessAuthWarn" }
    }

    /// 只读窗口的位置，不读内容，不需要任何权限。
    private static func settingsFrame() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.processIdentifier,
              let h = NSScreen.screens.first?.frame.height,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.lazy.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
            .first { $0.width > 400 && $0.height > 300 }
            .map { CGRect(x: $0.minX, y: h - $0.maxY, width: $0.width, height: $0.height) }
    }

    static func relaunch() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { app, _ in
            if app != nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
}

@MainActor
@Observable
final class GuideState {
    /// 已经把用户带到系统设置的那一页。
    var led = false
}

private struct GuideCard: View {
    let grant: Grant
    let state: GuideState
    let close: () -> Void

    /// 系统正在当面问，还没走到系统设置。
    private var asking: Bool { grant.listed && !state.led }

    private var head: String {
        guard asking else { return L("把左边的图标拖进「\(grant.title)」", "Drag the icon into \(grant.title)") }
        if case .control(let a?) = grant { return L("允许扶摇操作「\(a.name)」", "Allow FuYao to control \(a.name)") }
        return L("选择允许扶摇操作的应用", "Choose which apps FuYao can control")
    }

    private var detail: String {
        if asking { return L("没有看到系统提示？可以手动打开系统设置。", "If no prompt appears, open System Settings.") }
        if grant.listed { return L("选择需要操作的应用，再点「完成」。", "Select the apps, then click Done.") }
        if screen { return L("打开开关后重新打开扶摇。如果已开启但无效，先移除旧副本。", "Turn it on and reopen FuYao. If access still fails, remove the old entry first.") }
        return L("打开开关后，这里会自动收起。", "This guide closes when access is granted.")
    }

    private var screen: Bool { if case .screen = grant { true } else { false } }

    var body: some View {
        HStack(spacing: 16) {
            AppDrag().frame(width: 72, height: 72).help(L("拖入系统设置的列表", "Drag into System Settings"))
            VStack(alignment: .leading, spacing: 5) {
                Text(head).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Ink.quiet)
                HStack(spacing: 4) {
                    if asking { Button(L("打开系统设置", "System Settings")) { AccessGuide.shared.lead(grant) }.buttonStyle(PillButton(kind: .soft)) }
                    if screen { Button(L("重新打开扶摇", "Reopen FuYao")) { AccessGuide.relaunch() }.buttonStyle(PillButton(kind: .soft)) }
                    Button(L("在访达中显示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }.buttonStyle(PillButton(kind: screen || asking ? .plain : .soft))
                    Button(L("关闭", "Close"), action: close).buttonStyle(PillButton())
                }
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(width: 536, height: 138)
        .glass(24, milk: 0.95, lift: 0.7)
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 可以拖出去的扶摇本体。拖的是应用文件，和从访达里拖一样。
private struct AppDrag: NSViewRepresentable {
    func makeNSView(context _: Context) -> Icon { Icon() }
    func updateNSView(_: Icon, context _: Context) {}

    final class Icon: NSImageView, NSDraggingSource {
        init() {
            super.init(frame: .zero)
            image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
            image?.size = NSSize(width: 72, height: 72)
            imageScaling = .scaleProportionallyUpOrDown
            setAccessibilityLabel(L("扶摇，拖进系统设置的列表", "FuYao, drag into System Settings"))
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with _: NSEvent) {}
        override func mouseDragged(with e: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds, contents: image)
            beginDraggingSession(with: [item], event: e, source: self)
        }

        func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation { [.copy, .link, .generic] }
    }
}
