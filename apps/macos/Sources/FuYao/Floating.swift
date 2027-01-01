import AppKit
import FuYaoKit
import SwiftUI

@MainActor @Observable
final class PanelViewport {
    var limit = CGSize(width: 1000, height: 736)
    func fit(_ visible: CGRect) {
        limit = CGSize(width: max(300, visible.width - 28), height: min(840, max(260, visible.height - 28)))
    }
}

/// 无边框浮层。能输入文字，但不把用户正在用的应用挤到后台。窗口比卡片大，多出来的部分透明，点得穿。
final class FloatingPanel: NSPanel {
    static let size = NSSize(width: Layout.barWidth + 88, height: Layout.barHeight + 80)
    let viewport = PanelViewport()
    private var trim: Task<Void, Never>?
    /// 卡片顶边到窗口顶边，留给阴影。
    static let inset: CGFloat = 32
    private static let key = "panel.spot"

    var mouse: () -> CGPoint = { NSEvent.mouseLocation }
    var onResign: () -> Void = {}
    var onTap: () -> Void = {}
    private var card = CGSize(width: Layout.barWidth, height: Layout.barHeight)
    private var spot = Spot.home
    enum Coverage { case guide, numbers, action }
    private var exclusions: [Coverage: [CGRect]] = [:]
    private var releaseTarget: Task<Void, Never>?
    var onResize: () -> Void = {}

    /// Overlay windows use AX coordinates, AppKit uses a bottom-left origin.
    /// This displacement is ephemeral. Only an actual drag changes the
    /// preference that positions the next session.
    func avoid(_ rects: [CGRect], for group: Coverage) {
        guard let topEdge = NSScreen.screens.first?.frame.maxY else { return }
        let boxes = rects.map { CGRect(x: $0.minX, y: topEdge - $0.maxY, width: $0.width, height: $0.height) }
        guard (exclusions[group] ?? []) != boxes else { return }
        exclusions[group] = boxes.isEmpty ? nil : boxes
        guard isVisible, grab == nil, let v = screen(at: top) else { return }
        let next = origin(v)
        if frame.origin != next { setFrameOrigin(next) }
    }

    func protect(_ rect: CGRect?) {
        releaseTarget?.cancel()
        releaseTarget = nil
        guard let rect else { avoid([], for: .action); return }
        avoid([rect], for: .action)
        releaseTarget = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_400))
            if !Task.isCancelled { self?.avoid([], for: .action) }
        }
    }

    private func preferredTop(in visible: CGRect) -> CGPoint {
        let labels = (exclusions[.guide] ?? []) + (exclusions[.numbers] ?? [])
        return spot.top(card: card, in: visible, avoiding: labels, protecting: exclusions[.action]?.first)
    }
    private var grab: PanelDrag?
    private enum Press { case field, control }
    private var press: Press?
    /// 收小的时候整块都能拖，按在哪里都行。
    var small: () -> Bool = { false }

    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        if let d = Prefs.store.data(forKey: Self.key), let s = try? JSONDecoder().decode(Spot.self, from: d) { spot = s }
    }

    override func resignKey() {
        super.resignKey()
        onResign()
    }

    /// 把键盘还给下面的应用，自己留在原处。系统没有「只放开键盘」的做法，退一下再回来，应用那边才会重新接手。
    func yield(typing: Bool) -> Bool {
        guard isKeyWindow else { return true }
        guard !typing, (firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        orderOut(nil)
        orderFrontRegardless()
        return true
    }

    private func screen(at p: CGPoint) -> NSRect? { (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.visibleFrame }
    /// 卡片顶边中点，屏幕坐标。
    private var top: CGPoint { CGPoint(x: frame.midX, y: frame.maxY - Self.inset) }
    var surfaceFrame: CGRect { CGRect(x: top.x - card.width / 2, y: top.y - card.height, width: card.width, height: card.height) }
    /// 花在屏幕上的位置，指针从这里出发，也回到这里。
    var bloom: CGPoint { CGPoint(x: frame.midX, y: top.y - min(27, card.height / 2)) }
    private func origin(_ v: NSRect) -> CGPoint {
        let t = preferredTop(in: v)
        return alignedOrigin(top: t, size: frame.size)
    }

    /// NSPanel rounds setFrameOrigin and setFrame differently on half points.
    /// Snap once, identically, for odd-width captions and the even-width bar.
    private func alignedOrigin(top: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: (top.x - size.width / 2).rounded(), y: (top.y + Self.inset - size.height).rounded())
    }

    /// 出现在鼠标所在的那块屏幕，停在上次放的位置。
    func place() {
        cancelDrag()
        guard let v = screen(at: mouse()) else { return }
        viewport.fit(v)
        setFrameOrigin(origin(v))
    }

    func displayChanged() {
        cancelDrag()
        guard isVisible, let v = screen(at: top) else { return }
        viewport.fit(v)
        resize(to: windowSize, in: v)
        onResize()
    }

    private var windowSize: CGSize { .init(width: card.width + 88, height: card.height + 80) }

    /// 卡片大小变了：装得下就不动，装不下就让进屏幕里。
    func fit(_ size: CGSize) {
        let size = CGSize(width: ceil(size.width), height: ceil(size.height))
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1,
              size != card, let v = screen(at: top) else { return }
        card = size
        onResize()
        trim?.cancel()
        let goal = windowSize
        let growing = goal.width > frame.width || goal.height > frame.height
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if growing || still {
            resize(to: goal, in: v)
        } else {
            // Keep the previous shadow room during the collapse, then release it.
            trim = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled, let self, self.grab == nil else { return }
                self.resize(to: goal, in: self.screen(at: self.top) ?? v)
            }
        }
    }

    private func resize(to goal: CGSize, in v: CGRect) {
        let t = grab == nil ? preferredTop(in: v) : top
        let box = CGRect(origin: alignedOrigin(top: t, size: goal), size: goal)
        if frame != box { setFrame(box, display: true, animate: false) }
    }

    private func cancelDrag() {
        grab = nil
        press = nil
    }

    /// SwiftUI reports the first movement after a threshold. Include that
    /// movement too, then use global points so the moving window cannot feed
    /// its own displacement back into the gesture.
    func drag(translation: CGSize) {
        guard press == nil else { return }
        let at = mouse()
        if grab == nil {
            grab = PanelDrag(from: .init(x: at.x - translation.width, y: at.y + translation.height), top: top)
        }
        if let t = grab?.move(to: at) { setFrameOrigin(alignedOrigin(top: t, size: frame.size)) }
    }

    func drop() {
        guard press == nil, let drag = grab else { return }
        grab = nil
        guard let v = screen(at: top) else { return }
        if drag.moved {
            viewport.fit(v)
            let point = Spot(top: top, in: v).top(card: card, in: v)
            remember(Spot(top: point, in: v), v)
            onResize()
        } else {
            // Content or the exclusions may have changed during the click.
            // Restore the saved anchor without writing the temporary position.
            let next = origin(v)
            if next != frame.origin { setFrameOrigin(next) }
        }
        if frame.size != windowSize { resize(to: windowSize, in: v) }
    }

    func goHome() { if let v = screen(at: top) { remember(.home, v) } }

    private func remember(_ s: Spot, _ v: NSRect) {
        spot = s
        Prefs.store.set(try? JSONEncoder().encode(s), forKey: Self.key)
        let o = origin(v)
        guard frame.origin != o else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !isVisible {
            setFrameOrigin(o)
            return
        }
        let next = CGRect(origin: o, size: frame.size)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(next, display: true)
        }
    }

    /// 输入框会独占鼠标。里面没字时没什么可选的，按住它也能拖走整块面板。
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown where small() || overEmptyField(e):
            let control = small()
            press = control ? .control : .field
            grab = PanelDrag(from: mouse(), top: top)
            if control { super.sendEvent(e) }
            else if !isKeyWindow { makeKey() }
        case .leftMouseDragged where press != nil:
            let wasMoving = grab?.moved == true
            guard let t = grab?.move(to: mouse()) else { return }
            if !wasMoving && press == .control { away(e) }
            setFrameOrigin(alignedOrigin(top: t, size: frame.size))
        case .leftMouseUp where press != nil:
            let control = press == .control
            let moved = grab?.moved == true
            press = nil
            drop()
            if control {
                if moved { away(e) } else { super.sendEvent(e) }
            } else if !moved { onTap() }
        default: super.sendEvent(e)
        }
    }

    private func away(_ e: NSEvent) {
        let out = NSEvent.mouseEvent(with: e.type, location: CGPoint(x: -4000, y: -4000), modifierFlags: [], timestamp: e.timestamp, windowNumber: windowNumber, context: nil, eventNumber: e.eventNumber, clickCount: 1, pressure: e.pressure)
        if let out { super.sendEvent(out) }
    }

    private func overEmptyField(_ e: NSEvent) -> Bool {
        guard let c = contentView, let root = c.superview else { return false }
        switch c.hitTest(root.convert(e.locationInWindow, from: nil)) {
        case let t as NSTextView: return t.string.isEmpty && !t.hasMarkedText()
        case let f as NSTextField: return f.isEditable && f.stringValue.isEmpty
        default: return false
        }
    }
}

/// 面板不是当前窗口时，第一下点击也直接生效。
final class PanelHost<V: View>: NSHostingView<V> {
    required init(rootView: V) {
        super.init(rootView: rootView)
        sizingOptions = []
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

