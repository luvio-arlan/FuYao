import AppKit
import FuYaoKit
import SwiftUI

/// A single pointing session. Targets remain bound to their original window.
/// Only small, click-through transparent windows are allocated, never a
/// continuous desktop capture. All geometry below is in global AX points.
@MainActor
final class Marks: NSObject {
    private struct Spot {
        let target: GuideTarget?
        let ordinal: Int?
        let note: String
        let window: NSPanel
        var frame: CGRect
        var placement: GuidePlacement?
        var displayedAt: TimeInterval = 0
    }
    private var pins: [Spot] = []
    var obstacle: () -> CGRect? = { nil }
    var reserve: ([CGRect]) -> Void = { _ in }
    func panelResized() { if !pins.isEmpty { scheduleRefresh() } }
    private var fade: Task<Void, Never>?
    private var layout: Task<Void, Never>?
    private var cadence = GuideCadence()
    private var watch: Any?
    private var press: GuideContact?
    var visited: (UUID) -> Void = { _ in }
    var interrupted: () -> Void = {}
    private var observer: AXObserver?
    private static var observers: [ObjectIdentifier: @MainActor () -> Void] = [:]
    var number: Int { pins.last?.window.windowNumber ?? 0 }

    func add(_ pin: GuideTarget) -> Bool {
        if pin.pid != ProcessInfo.processInfo.processIdentifier, NSWorkspace.shared.frontmostApplication?.processIdentifier != pin.pid { return false }
        if let other = pins.first?.target, other.pid != pin.pid { clear() }
        guard add(pin.original, pin.note, target: pin) else { return false }
        if observer == nil { observe(pin.pid) }
        if let observer { pin.observeGeometry(using: observer) }
        return true
    }

    func add(_ rect: CGRect, _ note: String, target: GuideTarget? = nil, ordinal: Int? = nil) -> Bool {
        if let prior = pins.firstIndex(where: { $0.frame == rect }) {
            if pins[prior].target == nil, target == nil, pins[prior].note == note,
               pins[prior].ordinal == ordinal, pins[prior].window.isVisible { return true }
            press = nil
            pins.remove(at: prior).window.close()
        }
        guard pins.count < 6 else { return false }
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.hidesOnDeactivate = false
        w.level = .popUpMenu
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        pins.append(Spot(target: target, ordinal: target?.step?.number ?? ordinal, note: note, window: w, frame: rect))
        redraw()
        guard w.isVisible else {
            pins.removeAll { $0.window === w }
            w.close()
            if pins.isEmpty { clear() } else { redraw() }
            return false
        }
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(35))
            if !Task.isCancelled { self?.clear() }
        }
        #if FUYAO_DEV
        if DevScript.quiet { return true }
        #endif
        if watch == nil {
            watch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                                                   .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
                guard let self, !AX.isMine(event) else { return }
                switch event.type {
                case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
                    // Quartz and AX both use top-left global display points.
                    // Never resample a cursor that moved since this event.
                    guard let cg = event.cgEvent else { self.press = nil; return }
                    self.hit(cg.location,kind:event.type,time:Double(cg.timestamp)/1_000_000_000,
                             process:cg.getIntegerValueField(.eventTargetUnixProcessID))
                case .scrollWheel, .rightMouseDown: self.clear()
                default: self.press = nil; self.scheduleRefresh()
                }
            }
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
                workspace.addObserver(self, selector: #selector(switched), name: name, object: nil)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(switched), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        return true
    }

    private func observe(_ pid: pid_t) {
        guard AXObserverCreate(pid, { observer, _, _, _ in
            // The source is only installed on the main run loop. A late event
            // has no entry after clear(), even if the AX object still exists.
            MainActor.assumeIsolated { Marks.observers[ObjectIdentifier(observer)]?() }
        }, &observer) == .success, let observer else { return }
        Self.observers[ObjectIdentifier(observer)] = { [weak self] in self?.scheduleRefresh() }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private var refreshRate: Int {
        pins.compactMap { $0.window.screen?.maximumFramesPerSecond }.max() ?? 60
    }

    private func scheduleRefresh() {
        guard !pins.isEmpty else { return }
        let hz = refreshRate
        if let due = cadence.notify(at: ProcessInfo.processInfo.systemUptime, hz: hz) { enqueue(at: due) }
    }

    private func enqueue(at due: TimeInterval) {
        layout?.cancel()
        layout = Task { [weak self] in
            let delay = due - ProcessInfo.processInfo.systemUptime
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            self.layout = nil
            self.refresh()
        }
    }

    private func refresh() {
        let start = ProcessInfo.processInfo.systemUptime
        var moved = false
        for i in pins.indices.reversed() {
            guard let target = pins[i].target else { continue }
            if let frame = target.currentFrame {
                if pins[i].frame != frame {
                    moved = true
                    press = nil
                    pins[i].displayedAt = 0
                    pins[i].frame = frame
                }
            } else {
                press = nil
                pins.remove(at: i).window.close()
            }
        }
        guard !pins.isEmpty else { clear(); return }
        redraw()
        let end = ProcessInfo.processInfo.systemUptime
        let hz = refreshRate
        if let next = cadence.finished(start: start, end: end, moved: moved, hz: hz) {
            enqueue(at: next)
        }
    }

    private func redraw() {
        guard let top = NSScreen.screens.first?.frame.height else { return }
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }
        reserve(pins.map(\.frame))
        let screens = NSScreen.screens.map { flip($0.frame) }
        var avoid = [obstacle()].compactMap { $0.map(flip) } + pins.map(\.frame)
        for i in pins.indices {
            let p = pins[i]
            let center = CGPoint(x: p.frame.midX, y: p.frame.midY)
            let order = p.ordinal ?? (pins.count > 1 ? i + 1 : nil)
            let width = ceil((p.note as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).width)
            let pad = CGFloat(order == nil ? 26 : 49)
            let size = CGSize(width: min(255, max(32, width + pad)), height: width + pad > 255 ? 54 : 34)
            guard let screen = screens.first(where: { $0.contains(center) }),
                  let position = GuidePlacement(target: p.frame, label: size, screen: screen, avoiding: avoid) else {
                press = nil
                pins[i].displayedAt = 0
                p.window.orderOut(nil)
                continue
            }
            avoid.append(position.tag)
            let host = p.window.contentView as? NSHostingView<GuideDrawing>
            let frame = flip(position.extent)
            let same = host.map { $0.rootView.order == order && $0.rootView.note == p.note
                && position.sameDrawing(as: $0.rootView.place) } ?? false
            if same, p.displayedAt > 0, p.window.isVisible, p.placement?.extent == position.extent { continue }
            press = nil
            pins[i].placement = position
            if p.window.frame.size == frame.size {
                p.window.setFrameOrigin(frame.origin)
            } else {
                p.window.setFrame(frame, display: false)
            }
            if !same {
                let drawing = GuideDrawing(place: position, note: p.note, order: order, animate: host == nil)
                if let host {
                    host.rootView = drawing
                } else {
                    let view = NSHostingView(rootView: drawing)
                    view.sizingOptions = []
                    p.window.contentView = view
                }
            }
            #if FUYAO_DEV
            if DevScript.quiet { DevScript.park(p.window); continue }
            #endif
            if !p.window.isVisible { p.window.orderFrontRegardless() }
            pins[i].displayedAt = ProcessInfo.processInfo.systemUptime
        }
    }

    private func hit(_ cursor: CGPoint, kind: NSEvent.EventType, time: TimeInterval, process: Int64) {
        if let pin = pins.first, let target = pin.target, let id = target.step?.marker {
            guard pin.window.isVisible, pin.displayedAt > 0 else { press = nil; scheduleRefresh(); return }
            func contact() -> GuideContact? {
                target.contact(at:cursor,displayed:pin.frame,since:pin.displayedAt,event:time,process:process)
            }
            switch kind {
            case .leftMouseDown:
                press = contact()
                if press == nil { scheduleRefresh() }
            case .leftMouseDragged:
                if press?.follows(cursor,frame:pin.frame,marker:id) != true { press = nil }
            case .leftMouseUp:
                let accepted = press?.released(contact())
                press = nil
                if let accepted { visited(accepted) } else { scheduleRefresh() }
            default: break
            }
            return
        }
        guard kind == .leftMouseDown else { return }
        if let i = pins.firstIndex(where: { $0.frame.insetBy(dx: -6, dy: -6).contains(cursor) }) {
            pins.remove(at: i).window.close()
        }
        if pins.isEmpty { clear() } else { scheduleRefresh() }
    }

    @objc private func switched() {
        clear()
        interrupted()
    }

    func clear() {
        press = nil
        fade?.cancel()
        layout?.cancel()
        layout = nil
        cadence = GuideCadence()
        pins.forEach { $0.window.close() }
        pins.removeAll()
        reserve([])
        if let watch { NSEvent.removeMonitor(watch) }
        watch = nil
        if let observer {
            Self.observers[ObjectIdentifier(observer)] = nil
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }
}

/// Stroke toward the control, stopping just short of its hit target. A white
/// keyline protects the blue stroke over photos and dark toolbars.
struct GuideDrawing: View {
    let place: GuidePlacement
    let note: String
    let order: Int?
    let animate: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityDifferentiateWithoutColor) private var contrast
    @State private var drawn = false

    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - place.extent.minX, y: p.y - place.extent.minY) }
    private var paths: Path {
        let a = local(place.start), t = local(place.tip), v = local(place.control)
        let angle = atan2(t.y - v.y, t.x - v.x)
        var path = Path()
        path.move(to: a)
        path.addQuadCurve(to: t, control: v)
        for delta in [CGFloat(-0.58), 0.58] {
            path.move(to: t)
            path.addLine(to: CGPoint(x: t.x - cos(angle + delta) * 7, y: t.y - sin(angle + delta) * 7))
        }
        let ring = place.ring.offsetBy(dx: -place.extent.minX, dy: -place.extent.minY)
        let k = min(13, ring.height / 2, ring.width / 2)
        path.addRoundedRect(in: ring, cornerSize: .init(width: k, height: k), style: .continuous)
        return path
    }

    var body: some View {
        let path = paths.trim(from: 0, to: drawn || still || !animate ? 1 : 0)
        let tag = place.tag
        let blue = Color(hex: 0x1861DA)
        ZStack(alignment: .topLeading) {
            path.stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: contrast ? 6.5 : 5, lineCap: .round, lineJoin: .round))
            path.stroke(blue, style: StrokeStyle(lineWidth: contrast ? 3.5 : 2.6, lineCap: .round, lineJoin: .round))
            HStack(spacing: 6) {
                if let order {
                    Text(String(order)).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(blue)
                        .frame(width: 20, height: 20)
                        .background(.white, in: .circle)
                }
                if !note.isEmpty {
                    Text(verbatim: note).font(.system(size: 14, weight: .medium))
                        .lineLimit(2).multilineTextAlignment(.leading)
                } else if order == nil { Image(systemName: "hand.point.up.left.fill") }
            }
            .padding(.leading, order == nil ? 10 : 6).padding(.trailing, 10)
            .foregroundStyle(.white)
            .frame(width: tag.width, height: tag.height)
            .background(blue, in: .rect(cornerRadius: min(17, tag.height / 2)))
            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.9), lineWidth: 1.25) }
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            .position(local(CGPoint(x: tag.midX, y: tag.midY)))
        }
        .frame(width: place.extent.width, height: place.extent.height)
        .allowsHitTesting(false)
        .onAppear { withAnimation(still || !animate ? nil : .easeOut(duration: 0.32)) { drawn = true } }
    }
}
