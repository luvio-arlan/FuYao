import AppKit
import FuYaoKit
import SwiftUI

/// 扶摇自己的指针。它只是画在屏幕上的一层，不是系统的鼠标：你的鼠标一直归你。
/// 从面板上的花里飞出来，做完再飞回去；移动时身后跟着花瓣，核验后五瓣绽开。
@MainActor
final class Pointer {
    /// 花在屏幕上的位置（左下角为原点）。
    var home: () -> CGPoint? = { nil }
    private var window: NSWindow?
    private var stage: Stage?
    private var watch: Task<Void, Never>?
    private var motion = PointerMotion()

    /// 返回还要多少秒到。
    func go(_ c: Actuator.Cue) -> Double {
        let screens = NSScreen.screens
        guard Prefs.shared.pointer, let h = screens.first?.frame.height else { clear(); return 0 }
        let r = CGRect(x: c.rect.minX, y: h - c.rect.maxY, width: c.rect.width, height: c.rect.height)
        guard let place = PointerPlacement(rect:r, typing:c.kind == .type, displays:screens.map(\.frame)) else {
            clear()
            return 0
        }
        let screen = screens[place.display], aim = place.aim
        let s = show(on: screen)
        dismissAfterPause()
        let o = screen.frame.origin
        let origin = home().flatMap { p in
            screen.frame.contains(p) ? CGPoint(x:p.x-o.x, y:p.y-o.y) : nil
        } ?? CGPoint(x:min(s.bounds.width-8,aim.x+120), y:max(8,aim.y-90))
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let move = motion.move(c.ticket, from:origin, presented:s.presented, to:aim,
                               width:min(r.width,r.height), pace:Prefs.shared.pace,
                               reversible:c.reversible, still:still, now:CACurrentMediaTime(), screen:s.bounds)
        let label = switch c.kind {
        case .press: c.title
        case .type: L("输入", "Type")
        case .scroll(let up): up ? L("向上", "Scroll up") : L("向下", "Scroll down")
        }
        s.fly(move, box:place.box, kind:c.kind, label:label, still:still)
        if c.ticket == nil { s.mark(after:move.duration) }
        return move.wait
    }

    func resolve(_ ticket: UUID, verified: Bool) {
        switch motion.response(to:ticket, verified:verified, now:CACurrentMediaTime()) {
        case .ignore: return
        case .dismiss: clear()
        case .mark(let delay):
            guard Prefs.shared.pointer else { clear(); return }
            stage?.mark(after:delay)
            dismissAfterPause()
        }
    }

    private func show(on screen: NSScreen) -> Stage {
        if let w = window, let s = stage, w.frame == screen.frame { return s }
        clear()
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        #if !FUYAO_DEV
        w.sharingType = .none
        #endif
        w.isReleasedWhenClosed = false
        let s = Stage(frame: NSRect(origin: .zero, size: screen.frame.size))
        w.contentView = s
        #if FUYAO_DEV
        if DevScript.quiet { DevScript.park(w) } else { w.orderFrontRegardless() }
        #else
        w.orderFrontRegardless()
        #endif
        (window, stage) = (w, s)
        return s
    }

    /// One cancellable deadline per cue. A late completion can never close
    /// the next display's window, even during the return flight.
    private func dismissAfterPause() {
        watch?.cancel()
        watch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_150))
            guard !Task.isCancelled, let self, let s = self.stage, let w = self.window else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let o = w.frame.origin
                let p = self.home().flatMap { w.frame.contains($0) ? CGPoint(x: $0.x - o.x, y: $0.y - o.y) : nil }
                if let flight = self.motion.depart(presented:s.presented, home:p, now:CACurrentMediaTime(), screen:s.bounds) {
                    s.leave(flight)
                    try? await Task.sleep(for: .seconds(flight.duration + 0.03))
                }
            }
            guard !Task.isCancelled, self.window === w, self.stage === s else { return }
            self.clear()
        }
    }

    func clear() {
        watch?.cancel()
        watch = nil
        motion = PointerMotion()
        window?.close()
        window = nil
        stage = nil
    }
}

/// 指针所在的一整层。全部是矢量图层，没有位图，也没有逐帧代码。
private final class Stage: NSView {
    private let body = CALayer(), tail = CALayer(), box = CAShapeLayer(), plate = CALayer(), words = CATextLayer()
    private var ghosts: [CAShapeLayer] = []
    private let glyph = CALayer()
    private var bearing: CGFloat = 0
    private var burst: CALayer?
    private var kind: Actuator.Cue.Kind = .press
    private var still = false
    var presented: CGPoint? { body.presentation()?.position }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityHidden(true)
        wantsLayer = true
        guard let root = layer else { return }
        box.fillColor = Self.color(1, 0.05)
        box.strokeColor = Self.color(1, 0.9)
        box.lineWidth = 2
        box.opacity = 0
        root.addSublayer(box)
        root.addSublayer(tail)
        for i in [2, 1, 0, 3, 4] {
            let g = CAShapeLayer()
            g.path = Self.arrow(0.8)
            g.fillColor = Self.color(i, 1)
            g.opacity = 0
            tail.addSublayer(g)
            ghosts.append(g)
        }
        let fill = CAGradientLayer(), mask = CAShapeLayer(), rim = CAShapeLayer()
        rim.path = Self.arrow(1)
        (rim.fillColor, rim.strokeColor, rim.lineWidth, rim.lineJoin) = (.white, .white, 4.5, .round)
        (rim.shadowColor, rim.shadowOpacity, rim.shadowRadius, rim.shadowOffset) = (NSColor(Ink.shade).cgColor, 0.34, 7, CGSize(width: 0, height: -4))
        mask.path = Self.arrow(1)
        mask.position = CGPoint(x: 0, y: 32)
        fill.frame = CGRect(x: 0, y: -32, width: 32, height: 32)
        fill.colors = [Self.color(0, 1), Self.color(1, 1), Self.color(2, 1)]
        (fill.startPoint, fill.endPoint, fill.mask) = (CGPoint(x: 0.05, y: 0.95), CGPoint(x: 0.62, y: 0.38), mask)
        glyph.addSublayer(rim)
        glyph.addSublayer(fill)
        body.addSublayer(glyph)
        body.opacity = 0
        plate.cornerRadius = 11
        (plate.shadowColor, plate.shadowOpacity, plate.shadowRadius, plate.shadowOffset) = (NSColor(Ink.shade).cgColor, 0.18, 6, CGSize(width: 0, height: -3))
        words.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        words.fontSize = 12
        words.truncationMode = .end
        plate.addSublayer(words)
        plate.opacity = 0
        root.addSublayer(plate)
        root.addSublayer(body)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    private static func color(_ i: Int, _ a: CGFloat) -> CGColor { NSColor(Color(hex: Petal.all[i].hex)).withAlphaComponent(a).cgColor }

    /// 尖端在原点，指向左上。圆角的两翼，中间收一道浅口。
    private static func arrow(_ k: CGFloat) -> CGPath {
        let p = CGMutablePath()
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: -y * k) }
        let tip = q(0, 0), r = q(30, 11.5), n = q(13, 13), b = q(11.5, 30)
        p.move(to: q(15, 5.75))
        p.addArc(tangent1End: r, tangent2End: n, radius: 2.6 * k)
        p.addArc(tangent1End: n, tangent2End: b, radius: 1.6 * k)
        p.addArc(tangent1End: b, tangent2End: tip, radius: 2.6 * k)
        p.addArc(tangent1End: tip, tangent2End: q(15, 5.75), radius: 1.5 * k)
        p.closeSubpath()
        return p
    }

    private func quietly(_ f: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        f()
        CATransaction.commit()
    }

    private func keys(_ path: String, _ v: [Any], _ d: Double, delay: Double = 0, times: [NSNumber]? = nil) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: path)
        (a.values, a.duration, a.keyTimes, a.fillMode) = (v, max(d, 0.001), times, .backwards)
        a.beginTime = CACurrentMediaTime() + delay
        return a
    }

    func fly(_ flight: PointerMotion.Flight, box target: CGRect, kind: Actuator.Cue.Kind, label: String, still: Bool) {
        self.kind = kind
        self.still = still
        let g = flight.glide, d = flight.duration
        let oldOpacity = body.presentation()?.opacity ?? body.opacity
        burst?.removeFromSuperlayer()
        burst = nil
        body.removeAllAnimations()
        plate.removeAllAnimations()
        box.removeAllAnimations()
        for ghost in ghosts { ghost.removeAllAnimations() }
        let rect: CGRect? = kind == .type || kind == .press ? target : nil
        let previous = bearing
        bearing = PointerArrow(tip:g.to,screen:bounds).angle
        glyph.removeAllAnimations()
        quietly {
            glyph.transform = CATransform3DMakeRotation(bearing,0,0,1)
            body.position = g.to
            body.opacity = 1
            for x in ghosts { x.position = g.to; x.transform = glyph.transform }
            name(label, destination:g.to, target:rect)
        }
        // Mark the target immediately, even on the fastest setting.
        if let rect { outline(rect, still:still) }
        guard !still else { return }
        if oldOpacity < 1 { body.add(keys("opacity", [oldOpacity, 1], 0.09), forKey: "fade") }
        guard d > 0 else { return }
        if previous != bearing && oldOpacity > 0 {
            let turn = atan2(sin(bearing-previous),cos(bearing-previous))
            let a = keys("transform.rotation.z",[previous,previous+turn],min(0.14,d))
            a.timingFunctions = [.init(name:.easeInEaseOut)]
            glyph.add(a,forKey:"edge")
        }
        let pts = g.samples(), far = hypot(g.to.x - g.from.x, g.to.y - g.from.y)
        let position = keys("position", pts, d)
        position.beginTime = flight.began
        body.add(position, forKey:"fly")
        let lean = min(0.22, far / 2200) * (g.to.x >= g.from.x ? -1 : 1)
        let turn = (0...20).map { sin(.pi * Glide.progress(Double($0)/20)) * lean }
        body.add(keys("transform.rotation.z", turn, d), forKey: "lean")
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return }
        for (i, x) in ghosts.enumerated() where far > 60 {
            let lag = 0.009 * Double(i + 1), size = 0.90 - 0.13 * Double(i), dim = 0.36 - 0.056 * Double(i)
            x.add(keys("position", pts, d, delay: lag), forKey: "fly")
            x.add(keys("transform.scale", [size, size, 0.3], d, delay: lag), forKey: "size")
            x.add(keys("opacity", [0, dim, dim, 0], d, delay: lag, times: [0, 0.25, 0.65, 1]), forKey: "fade")
        }
    }

    /// Called by a matching readback, or by the settings preview.
    func mark(after delay: Double) {
        guard !still, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        if case .scroll(let up) = kind {
            let y = up ? 22.0 : -22.0
            let a = keys("position.y", [0, y, 0], 0.32, delay: delay, times: [0, 0.42, 1])
            a.isAdditive = true
            a.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut)]
            body.add(a, forKey: "scroll")
        } else {
            let a = keys("transform.scale", [1, 0.84, 1.04, 1], 0.26, delay: delay, times: [0, 0.3, 0.7, 1])
            a.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
            body.add(a, forKey: "press")
            if !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                bloom(at:body.position, delay:delay)
            }
        }
    }

    /// 仅在核验且到达后，标志的五瓣从落点绽开。
    private func bloom(at p: CGPoint, delay: Double) {
        guard let root = layer else { return }
        let f = CALayer()
        burst = f
        f.position = p
        root.insertSublayer(f, below: body)
        for i in Petal.all.indices {
            let s = CAShapeLayer()
            let way = Double(i) / 5 * 2 * .pi + 0.3
            s.path = Self.drop
            s.fillColor = Self.color(i, 1)
            s.opacity = 0
            s.transform = CATransform3DMakeRotation(way, 0, 0, 1)
            f.addSublayer(s)
            let from = CATransform3DScale(CATransform3DMakeRotation(way - 0.5, 0, 0, 1), 0.2, 0.2, 1)
            let to = CATransform3DScale(CATransform3DTranslate(CATransform3DMakeRotation(way, 0, 0, 1), 17, 0, 0), 1, 1, 1)
            let end = CATransform3DScale(CATransform3DTranslate(CATransform3DMakeRotation(way + 0.12, 0, 0, 1), 24, 0, 0), 0.5, 0.5, 1)
            let a = keys("transform", [from, to, end], 0.5, delay: delay, times: [0, 0.5, 1])
            a.timingFunctions = [.init(controlPoints: 0.1, 0.8, 0.2, 1), .init(name: .easeIn)]
            s.add(a, forKey: "open")
            let o = keys("opacity", [0, 0.9, 0.75, 0], 0.5, delay: delay, times: [0, 0.12, 0.5, 1])
            s.add(o, forKey: "fade")
        }
    }

    /// 一片小花瓣，朝右。
    private static let drop: CGPath = {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addCurve(to: CGPoint(x: 14, y: 0), control1: CGPoint(x: 3, y: 5.5), control2: CGPoint(x: 10, y: 5.5))
        p.addCurve(to: .zero, control1: CGPoint(x: 10, y: -5.5), control2: CGPoint(x: 3, y: -5.5))
        return p
    }()

    private func outline(_ r: CGRect, still: Bool) {
        let b = r.insetBy(dx: -5, dy: -5), k = min(11, min(b.width, b.height) / 2)
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        quietly {
            box.path = CGPath(roundedRect: b, cornerWidth: k, cornerHeight: k, transform: nil)
            box.lineWidth = contrast ? 3 : 2
            box.strokeColor = contrast ? NSColor(Ink.accent).cgColor : Self.color(1,0.94)
            box.fillColor = contrast ? nil : Self.color(1,0.05)
        }
        box.add(keys("opacity", [1, 1, 0], 1.04, times: [0, 0.78, 1]), forKey: "fade")
        guard !still, !contrast else { return }
        let stroke = keys("strokeEnd", [0.24, 1], 0.16)
        stroke.timingFunctions = [.init(name: .easeOut)]
        box.add(stroke, forKey: "draw")
    }

    private func name(_ s: String, destination: CGPoint, target: CGRect?) {
        plate.opacity = 0
        guard !s.isEmpty else { return }
        let t = s.count > 14 ? s.prefix(14) + "…" : s
        let font = NSFont.systemFont(ofSize:12,weight:.medium)
        let w = min(198,ceil((t as NSString).size(withAttributes:[.font:font]).width))
        let size = CGSize(width:w+20,height:22)
        guard let frame = PointerLabel.frame(size:size, tip:destination, target:target, screen:bounds) else { return }
        let scale = window?.screen?.backingScaleFactor ?? 2
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        plate.backgroundColor = NSColor(Ink.surface).withAlphaComponent(solid || contrast ? 1 : 0.97).cgColor
        plate.borderColor = NSColor(contrast ? Ink.text : Ink.outline).cgColor
        plate.borderWidth = contrast ? 1 : 1/scale
        words.contentsScale = scale
        words.foregroundColor = NSColor(Ink.text).cgColor
        words.string = t
        words.frame = CGRect(x:10, y:2.5, width:w+2, height:16)
        plate.frame = frame
        plate.opacity = 1
        if !still { plate.add(keys("opacity",[0.3,1],0.1),forKey:"appear") }
    }

    func leave(_ flight: PointerMotion.Flight) {
        let g = flight.glide, d = flight.duration
        body.removeAllAnimations()
        plate.removeAllAnimations()
        burst?.removeFromSuperlayer()
        burst = nil
        quietly { body.position = g.to; body.opacity = 0; plate.opacity = 0 }
        let position = keys("position",g.samples(),d)
        position.beginTime = flight.began
        body.add(position,forKey:"fly")
        body.add(keys("transform.scale", [1, 0.35], d), forKey: "press")
        body.add(keys("opacity", [1, 1, 0], d, times: [0, 0.7, 1]), forKey: "fade")
    }
}
