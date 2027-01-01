import AppKit
import AVFoundation
import Carbon.HIToolbox
import Observation
import FuYaoKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let panel = FloatingPanel()
    let ui = PanelState()
    let engine: TaskEngine
    let pointer = Pointer()
    let marks = Marks()
    let overlay = NumberOverlay()
    let canvas = CanvasOverlay()
    private(set) lazy var stage = CenterStage(engine)
    private var localKeys: Any?
    private var hideTicket = 0
    private(set) lazy var status = StatusMenu(engine)
    private var hotKey: EventHotKeyRef?
    private(set) lazy var settings = SettingsWindow(engine, panel: ui)
    private var escapes: Any?
    private var movement: Any?
    private var gesture = TakeoverMovement()
    private var movementGeneration: UInt64?
    private var inputWatch: TakeoverWatch?
    private var lastEscape = 0.0
    /// 面板本来收着，是被叫名字叫出来的。事情完了再收回去。
    private var cameOut = false

    override init() {
        let dir = ProcessInfo.processInfo.environment["FUYAO_SUPPORT_DIR"].map { URL(filePath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "FuYao")
        var diagnostics = Prefs.shared.saveDiagnostics
        #if FUYAO_DEV
        if ProcessInfo.processInfo.environment["FUYAO_SCRIPT"] != nil { diagnostics = true }
        #endif
        engine = TaskEngine(support: dir, recordActivity: diagnostics)
        super.init()
    }

    func applicationWillTerminate(_: Notification) {
        inputWatch?.stop()
        engine.ledger.flush()
    }

    func applicationDidFinishLaunching(_: Notification) {
        // 扶摇一直是浅色的，不跟着系统变黑。
        NSApp.appearance = NSAppearance(named: .aqua)
        panel.contentView = PanelHost(rootView: PanelView(engine: engine, ui: ui, panel: panel, hide: { [weak self] in self?.hide() }))
        // 点到别处去了，又没在等你拿主意：收小，不挡着。
        panel.onResign = { [weak self] in
            guard let self, !self.ui.attaching, Prefs.shared.tuck, self.ui.draft.isEmpty, !self.engine.hearing, !self.engine.calling else { return }
            self.ui.compact = true
        }
        panel.small = { [ui, engine] in ui.compact && !engine.calling && !ui.hasDetail && ui.draft.isEmpty }
        panel.onTap = { [ui] in ui.focusField += 1 }
        ui.expand = { [weak self] in self?.expand() }
        engine.onCopyAnswer = { text in
            let board = NSPasteboard.general
            board.clearContents()
            return board.setString(text, forType: .string)
        }
        engine.pad.onChange = { [canvas] in canvas.apply($0) }
        engine.sketchScreen = { [canvas] in canvas.frame() }
        stage.home = { [panel] in panel.isVisible ? panel.surfaceFrame : nil }
        stage.inked = { [canvas] in canvas.inked }
        stage.onHold = { [ui] held in if ui.staged != held { ui.staged = held } }
        stage.start()
        ui.halt = { [weak self] in self?.halt() }
        ui.grant = { AccessGuide.shared.begin($0) }
        AccessGuide.shared.onBegin = { [weak self] in self?.panel.orderOut(nil) }
        AccessGuide.shared.onEnd = { [weak self] in
            self?.engine.granted()
            self?.summon()
        }
        pointer.home = { [panel] in panel.isVisible ? panel.bloom : nil }
        engine.actuator.onCueResult = { [pointer] id, verified in
            pointer.resolve(id, verified: verified)
        }
        engine.actuator.onCue = { [weak self, pointer, weak engine, ui] cue in
            // 开始在别的窗口里动手了：先收小让开，只留一小条说在做什么。
            self?.stage.stepAside()
            ui.returning = false
            if self?.panel.isVisible == true, engine?.busy == true, Prefs.shared.tuck, ui.draft.isEmpty { ui.compact = true }
            self?.panel.protect(cue.rect)
            return pointer.go(cue)
        }
        marks.visited = { [weak engine] id in engine?.visitedGuideMarker(id) }
        marks.interrupted = { [weak engine] in engine?.endWalk() }
        marks.reserve = { [weak panel] in panel?.avoid($0, for: .guide) }
        overlay.reserve = { [weak panel] in panel?.avoid($0, for: .numbers) }
        panel.onResize = { [weak marks] in marks?.panelResized() }
        marks.obstacle = { [panel] in panel.isVisible ? panel.surfaceFrame : nil }
        engine.onPoint = { [weak self, marks, ui] pin in
            if self?.panel.isVisible == true, ui.draft.isEmpty { ui.compact = true }
            return marks.add(pin)
        }
        engine.onClear = { [marks, panel, pointer] in panel.protect(nil); marks.clear(); pointer.clear() }
        engine.onNumbers = { [overlay] in overlay.show($0) }
        engine.onGuide = { [weak self] mode in
            guard let self else { return }
            switch mode {
            case .chooseFiles: self.ui.attach(to: self.engine)
            case .listFiles:
                self.ui.dismissDetail()
                self.ui.filesTurn = self.engine.turn
                self.ui.showFiles = !self.engine.materials.isEmpty
                if self.ui.showFiles && !self.engine.micActive { self.expand() }
            case .settings: self.openSettings()
            case .modelSettings: self.settings.show(.models)
            case .help: self.settings.show(.shortcuts)
            case .newTask: self.ui.startFresh()
            case .showDetails, .showGaps, .nextEdits, .previousEdits:
                let sheet = self.engine.confirmation?.sheet ?? self.engine.sheetReceipt
                self.ui.showFiles = false
                self.ui.showLedger = false
                self.ui.sheetPosition.move(mode, total: sheet?.report.changes.count ?? 0)
                self.ui.showResult = true
                if !self.engine.micActive && self.engine.confirmation == nil { self.expand() }
            case .hideDetails: self.ui.dismissDetail()
            default: break
            }
        }
        engine.onWake = { [weak self] in self?.wake() }
        engine.onRest = { [weak self] in
            guard let self, self.cameOut, !self.engine.calling else { return }
            self.hide()
        }
        engine.actuator.onYield = { [panel, ui] in panel.yield(typing: !ui.draft.isEmpty) }
        Prefs.shared.onSummon = { [weak self] in self?.bindHotKey() }
        settings.recenter = { [weak self] in self?.recenter() }
        settings.showPanel = { [weak self] in self?.summon() }
        ui.openSettings = { [weak self] in self?.openSettings() }
        ui.openModels = { [weak self] in self?.settings.show(.models) }
        Prefs.shared.onLanguage = { [weak self] in
            guard let self else { return }
            self.engine.relisten()
            self.settings.updateTitle()
            self.engine.refreshReport()
            self.panel.contentView = PanelHost(rootView: PanelView(engine: self.engine, ui: self.ui, panel: self.panel, hide: { [weak self] in self?.hide() }))
            self.ui.focusField += 1
        }
        #if FUYAO_DEV
        if DevScript.quiet {
            panel.place()
            DevScript.park(panel)
            ui.unfurled = true
            engine.loadApps(AppCatalog.scan())
            DevScript.runIfAsked(self)
            return
        }
        #endif
        observeDesktop()
        installStatusItem()
        installHotKey()
        watchEscape()
        watchMovement()
        engine.standByIfAllowed()
        Task.detached(priority: .userInitiated) {
            let list = AppCatalog.scan()
            await MainActor.run { self.engine.loadApps(list) }
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            Warmup.words()
        }
        NotificationCenter.default.addObserver(forName: .fuyaoAccessChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Warmup.words() }
        }
        if CommandLine.arguments.contains("--permissions") {
            settings.show(.access)
        } else if !AX.trusted, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined, !Prefs.store.bool(forKey: "welcomed") {
            // 第一次可直接试用随包示例，权限按需开启。
            Prefs.store.set(true, forKey: "welcomed")
            settings.show(.access)
        } else {
            summon()
        }
        #if FUYAO_DEV
        DevScript.runIfAsked(self)
        #endif
    }

    private func observeDesktop() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            center.addObserver(self, selector: #selector(desktopSuspended), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(desktopResumed), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(desktopResumed), name: NSWorkspace.screensDidWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(desktopResumed),
            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        // Supplement workspace events when the session locks without going to sleep.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(desktopSuspended),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    }

    @objc private func desktopResumed(_ notification: Notification) { engine.standByIfAllowed() }

    @objc private func desktopSuspended(_ notification: Notification) {
        engine.suspendDesktop()
        hideTicket += 1
        panel.orderOut(nil)
    }

    func applicationDidChangeScreenParameters(_: Notification) {
        if !canvas.isEmpty { engine.eraseDrawing() }
        panel.displayChanged()
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        summon()
        return false
    }

    func summon() {
        hideTicket += 1
        engine.ledger.log("hotkey")
        panel.place()
        panel.alphaValue = 1
        #if FUYAO_DEV
        if DevScript.quiet { DevScript.park(panel) } else { panel.makeKeyAndOrderFront(nil) }
        #else
        panel.makeKeyAndOrderFront(nil)
        #endif
        engine.summoned()
        ui.compact = false
        ui.focusField += 1
        ui.unfurled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [ui] in ui.unfurled = true }
    }

    /// 听到有人叫。露个面，但不抢正在用的窗口。
    private func wake() {
        #if FUYAO_DEV
        if DevScript.quiet { return }
        #endif
        if !panel.isVisible {
            hideTicket += 1
            cameOut = true
            panel.place()
            panel.alphaValue = 1
            ui.unfurled = true
            ui.compact = true
            panel.orderFrontRegardless()
        }
        engine.summoned()
    }

    func expand() {
        ui.compact = false
        #if FUYAO_DEV
        if DevScript.quiet { DevScript.park(panel) } else { panel.makeKeyAndOrderFront(nil) }
        #else
        panel.makeKeyAndOrderFront(nil)
        #endif
        engine.summoned()
        ui.focusField += 1
    }

    /// 收起面板就不再听话，最多留着待命，只认名字。
    func hide() {
        engine.cancelDelivery()
        engine.endWalk()
        engine.rest()
        cameOut = false
        engine.clearNumbers()
        marks.clear()
        hideTicket += 1
        let ticket = hideTicket
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 0 } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, ticket == self.hideTicket else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    /// 同一个快捷键：没开就唤起，在忙就叫停，收小了就展开，闲着就收起。
    @objc func toggle() {
        if !panel.isVisible { summon() } else if engine.busy || engine.confirmation != nil || engine.micActive { halt() } else if ui.compact { expand() } else { hide() }
    }

    /// 在任何应用里连按两下 Esc 都能叫停。自己投给应用的按键带着记号，不算。
    private func watchEscape() {
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, !e.isARepeat, !AX.isMine(e), self.panel.isKeyWindow else { return e }
            let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
            if let input = self.panel.firstResponder as? NSTextView {
                if input.hasMarkedText() { return e }
                if flags == .shift && (e.keyCode == UInt16(kVK_Return) || e.keyCode == UInt16(kVK_ANSI_KeypadEnter)) &&
                    input.isEditable && input.string == self.ui.draft {
                    input.insertText("\n", replacementRange: input.selectedRange())
                    return nil
                }
            }
            // 收成小条时也还握着键盘：Esc 停下，一打字输入栏就回来，第一个字母不丢。
            if self.ui.compact, flags.isEmpty || flags == .shift, !(self.panel.firstResponder is NSTextView) {
                if e.keyCode == UInt16(kVK_Escape) {
                    if self.engine.busy || self.engine.micActive { self.halt() } else { self.hide() }
                    return nil
                }
                if !self.engine.micActive, let c = e.characters?.unicodeScalars.first, c.value >= 0x20, c.value < 0xF700, c.value != 0x7F {
                    self.ui.launch = nil
                    self.expand()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [panel = self.panel] in panel.sendEvent(e) }
                    return nil
                }
            }
            if flags == .command {
                switch e.keyCode {
                case UInt16(kVK_ANSI_Comma): self.openSettings()
                case UInt16(kVK_ANSI_D): self.engine.toggleMic()
                case UInt16(kVK_ANSI_N): self.engine.reset(); self.ui.startFresh()
                case UInt16(kVK_ANSI_Period): self.halt()
                case UInt16(kVK_ANSI_M): self.ui.compact = true
                case UInt16(kVK_ANSI_O): self.ui.attach(to: self.engine)
                default: return e
                }
                return nil
            }
            if flags == [.command, .shift], e.keyCode == UInt16(kVK_ANSI_M) {
                self.ui.openModels()
                return nil
            }
            return e
        }
        escapes = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] e in
            guard let self, !AX.isMine(e) else { return }
            if e.type == .keyDown && e.keyCode == UInt16(kVK_Escape) {
                guard !e.isARepeat else { return }
                if e.timestamp - self.lastEscape <= 1 {
                    self.halt()
                    self.lastEscape = 0
                } else { self.lastEscape = e.timestamp }
                return
            }
            if !self.engine.numbers.isEmpty { self.engine.clearNumbers() }
            guard Prefs.shared.userTakeover, self.engine.yieldsToInput,
                  e.type != .scrollWheel || abs(e.scrollingDeltaY) + abs(e.scrollingDeltaX) >= 2 else { return }
            self.engine.takeOver(at:e.timestamp)
        }
    }

    /// A high-frequency mouse monitor is unnecessary while idle or reading
    /// an answer. Re-arm only when the observed turn or its scope changes.
    private func watchMovement() {
        let revision: UInt64? = withObservationTracking {
            Prefs.shared.userTakeover ? engine.takeoverGeneration : nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchMovement() }
        }
        guard revision != movementGeneration else { return }
        movementGeneration = revision
        inputWatch?.stop()
        inputWatch = nil
        gesture = TakeoverMovement()
        if let movement { NSEvent.removeMonitor(movement) }
        movement = nil
        guard let revision else { return }
        inputWatch = engine.watchTakeover()
        movement = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] event in
            guard let self, self.movementGeneration == revision, self.engine.takeoverGeneration == revision, !AX.isMine(event),
                  self.gesture.move(dx: event.deltaX, dy: event.deltaY, time: event.timestamp),
                  Prefs.shared.userTakeover, self.engine.yieldsToInput else { return }
            self.engine.takeOver(at:self.gesture.onset ?? event.timestamp)
        }
    }

    private func installHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue()
            MainActor.assumeIsolated { me.toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        bindHotKey()
    }

    private func bindHotKey() {
        if let k = hotKey { UnregisterEventHotKey(k); hotKey = nil }
        let mods = switch Prefs.shared.summon { case .option: optionKey; case .control: controlKey; case .commandShift: cmdKey | shiftKey }
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(mods), EventHotKeyID(signature: 0x4655_5941, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }

    private func installStatusItem() {
        status.summon = { [weak self] in self?.summon() }
        status.fresh = { [weak self] in
            self?.engine.reset()
            self?.ui.startFresh()
            self?.summon()
        }
        status.settings = { [weak self] in self?.openSettings() }
        status.halt = { [weak self] in self?.halt() }
        status.install()
    }

    @objc private func recenter() { panel.goHome(); if !panel.isVisible { summon() } }
    @objc private func halt() {
        // 手上没有事时再按两下 Esc，就是把屏幕上的画擦掉。
        if !engine.busy, !engine.micActive, engine.confirmation == nil, engine.question == nil, engine.drawing {
            engine.eraseDrawing()
            return
        }
        // 手上有事就只停事，麦克风接着听，马上能说下一句。
        if engine.busy || engine.confirmation != nil || engine.question != nil || engine.consent != nil || engine.speaking { engine.stop() }
        else { engine.rest() }
        (ui.launch, ui.returning) = (nil, false)
        ui.compact = engine.micActive
    }
    @objc private func openSettings() { settings.show(.general) }
}

enum AppBuild {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    static let revision = Bundle.main.object(forInfoDictionaryKey: "FuYaoGitRevision") as? String ?? ""
}

@main
@MainActor
enum FuYaoMain {
    static func main() {
        // Run through Launch Services to diagnose this signed copy. No
        // prompts, settings writes, input monitors, network or actual capture.
        if CommandLine.arguments.dropFirst().contains("--diagnose") {
            let app = Bundle.main
            let report: [String: Any] = [
                "bundle": app.bundleIdentifier ?? "",
                "version": AppBuild.version, "build": AppBuild.number, "revision": AppBuild.revision,
                "control": AX.trusted, "controlAll": AX.everywhere,
                "microphone": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                "windowCapture": CGPreflightScreenCaptureAccess(),
                "localRunner": app.url(forAuxiliaryExecutable: "FuYaoLocal") != nil,
                "metalLibrary": app.url(forResource: "default", withExtension: "metallib") != nil
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) {
                print(String(decoding: data, as: UTF8.self))
            }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = editMenu()
        withExtendedLifetime(delegate) { app.run() }
    }

    /// 无菜单栏应用也需要编辑菜单，复制粘贴撤销才有快捷键。
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: L("编辑", "Edit"))
        edit.addItem(withTitle: L("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let root = NSMenu(), slot = NSMenuItem()
        slot.submenu = edit
        root.addItem(slot)
        return root
    }
}
