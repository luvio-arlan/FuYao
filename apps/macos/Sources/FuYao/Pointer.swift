import AppKit
import FuYaoKit
import SwiftUI

/// 扶摇自己的指针。它只是画在屏幕上的一层，不是系统的鼠标：你的鼠标一直归你。
/// 从面板上的花里飞出来，做完再飞回去；移动时身后跟着花瓣，按下时五瓣绽开。
@MainActor
final class Pointer {
    /// 花在屏幕上的位置（左下角为原点）。
    var home: () -> CGPoint? = { nil }
    private var window: NSWindow?
    private var stage: Stage?
    private var watch: Task<Void, Never>?

    /// 返回还要多少秒到。
    func go(_ c: Actuator.Cue) -> Double {
        guard Prefs.shared.pointer, let h = NSScreen.screens.first?.frame.height else { return 0 }
        let r = CGRect(x: c.rect.minX, y: h - c.rect.maxY, width: c.rect.width, height: c.rect.height)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) }) else { return 0 }
        let s = show(on: screen)
        dismissAfterPause()
        let o = screen.frame.origin
        let aim = CGPoint(x: (c.kind == .type ? r.minX + min(26, r.width / 2) : r.midX) - o.x, y: r.midY - o.y)
        if s.away, let p = home(), screen.frame.contains(p) { s.start(CGPoint(x: p.x - o.x, y: p.y - o.y)) } else if s.away { s.start(CGPoint(x: aim.x + 120, y: aim.y - 90)) }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let g = Glide(from: s.now, to: aim, width: min(r.width, r.height), pace: Prefs.shared.pace)
        let label = switch c.kind { case .press: c.title; case .type: L("输入", "Type"); case .scroll(let up): up ? L("向上", "Scroll up") : L("向下", "Scroll down") }
        s.fly(g, box: c.kind == .press || c.kind == .type ? r.offsetBy(dx: -o.x, dy: -o.y) : nil, scroll: { if case .scroll(let up) = c.kind { up } else { nil } }(), label: label, still: still)
        return Prefs.shared.pace.waits && !still ? g.duration : 0
    }

    private func show(on screen: NSScreen) -> Stage {
        if let w = window, let s = stage, w.frame == screen.frame { return s }
        window?.close()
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
                let p = self.home().flatMap { w.frame.contains($0) ? CGPoint(x: $0.x - o.x, y: $0.y - o.y) : nil } ?? s.now
                s.leave(Glide(from: s.now, to: p, width: 40, pace: .even))
                try? await Task.sleep(for: .milliseconds(340))
            }
            guard !Task.isCancelled, self.window === w, self.stage === s else { return }
            self.clear()
        }
    }

    func clear() {
        watch?.cancel()
        watch = nil
        window?.close()
        window = nil
        stage = nil
    }
}

/// 指针所在的一整层。全部是矢量图层，没有位图，也没有逐帧代码。
private final class Stage: NSView {
    private let body = CALayer(), tail = CALayer(), box = CAShapeLayer(), plate = CALayer(), words = CATextLayer()
    private var ghosts: [CAShapeLayer] = []
    private(set) var away = true
    var now: CGPoint { away ? body.position : (body.presentation() ?? body).position }

    override init(frame: NSRect) {
        super.init(frame: frame)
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
        body.addSublayer(rim)
        body.addSublayer(fill)
        body.opacity = 0
        plate.backgroundColor = NSColor.white.withAlphaComponent(0.94).cgColor
        plate.cornerRadius = 11
        (plate.shadowColor, plate.shadowOpacity, plate.shadowRadius, plate.shadowOffset) = (NSColor(Ink.shade).cgColor, 0.18, 6, CGSize(width: 0, height: -3))
        words.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        words.fontSize = 12
        words.foregroundColor = NSColor(Ink.text).cgColor
        words.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        plate.addSublayer(words)
        plate.opacity = 0
        body.addSublayer(plate)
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

    func start(_ p: CGPoint) {
        quietly { body.position = p; body.removeAllAnimations(); for g in ghosts { g.position = p } }
    }

    private func keys(_ path: String, _ v: [Any], _ d: Double, delay: Double = 0, times: [NSNumber]? = nil) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: path)
        (a.values, a.duration, a.keyTimes, a.fillMode) = (v, max(d, 0.001), times, .backwards)
        a.beginTime = CACurrentMediaTime() + delay
        return a
    }

    func fly(_ g: Glide, box target: CGRect?, scroll: Bool?, label: String, still: Bool) {
        let d = still ? 0 : g.duration, pts = g.samples(), far = hypot(g.to.x - g.from.x, g.to.y - g.from.y)
        let first = away
        away = false
        name(label, destination: g.to)
        body.removeAllAnimations()
        box.removeAllAnimations()
        for g in ghosts { g.removeAllAnimations() }
        quietly {
            body.position = g.to
            body.opacity = 1
            for x in ghosts { x.position = g.to }
        }
        if still {
            if let target { outline(target, d, still: true) }
            return
        }
        if first { body.add(keys("opacity", [0, 1], 0.12), forKey: "fade") }
        if d > 0 {
            body.add(keys("position", pts, d), forKey: "fly")
            // 顺着去的方向微微侧身，落点前转正。
            let lean = min(0.26, far / 2200) * (g.to.x >= g.from.x ? -1 : 1)
            let turn = stride(from: 0.0, through: 1, by: 0.05).map { sin(.pi * Glide.progress($0)) * lean }
            body.add(keys("transform.rotation.z", turn, d), forKey: "lean")
            for (i, x) in ghosts.enumerated() where far > 60 {
                let lag = 0.011 * Double(i + 1), size = 0.95 - 0.13 * Double(i), dim = 0.5 - 0.07 * Double(i)
                x.add(keys("position", pts, d, delay: lag), forKey: "fly")
                x.add(keys("transform.scale", [size, size, 0.3], d + 0.1, delay: lag), forKey: "size")
                x.add(keys("opacity", [0, dim, dim, 0], d + 0.1, delay: lag, times: [0, 0.25, 0.7, 1]), forKey: "fade")
            }
        }
        if let target { outline(target, d) }
        if let up = scroll {
            let y = up ? 26.0 : -26.0
            let a = keys("position.y", [0, y, 0], 0.42, delay: d, times: [0, 0.42, 1])
            a.isAdditive = true
            a.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut)]
            body.add(a, forKey: "scroll")
        } else {
            let a = keys("transform.scale", [1, 0.8, 1.06, 1], 0.34, delay: max(0, d - 0.04), times: [0, 0.3, 0.7, 1])
            a.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
            body.add(a, forKey: "press")
            if !still { bloom(at: g.to, delay: d) }
        }
    }

    /// 按下的一瞬，标志的五瓣从落点绽开。
    private func bloom(at p: CGPoint, delay: Double) {
        guard let root = layer else { return }
        let f = CALayer()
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
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.6) { f.removeFromSuperlayer() }
    }

    /// 一片小花瓣，朝右。
    private static let drop: CGPath = {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addCurve(to: CGPoint(x: 14, y: 0), control1: CGPoint(x: 3, y: 5.5), control2: CGPoint(x: 10, y: 5.5))
        p.addCurve(to: .zero, control1: CGPoint(x: 10, y: -5.5), control2: CGPoint(x: 3, y: -5.5))
        return p
    }()

    private func outline(_ r: CGRect, _ d: Double, still: Bool = false) {
        let b = r.insetBy(dx: -5, dy: -5), k = min(11, min(b.width, b.height) / 2)
        quietly { box.path = CGPath(roundedRect: b, cornerWidth: k, cornerHeight: k, transform: nil) }
        let begin = max(0, d - 0.12)
        box.add(keys("opacity", [0, 1, 1, 0], 0.85, delay: begin, times: [0, 0.15, 0.55, 1]), forKey: "fade")
        guard !still else { return }
        let s = keys("strokeEnd", [0, 1], 0.26, delay: begin)
        s.timingFunctions = [.init(name: .easeOut)]
        box.add(s, forKey: "draw")
    }

    private func name(_ s: String, destination: CGPoint) {
        let t = s.count > 14 ? s.prefix(14) + "…" : s
        let w = ceil((t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width)
        // 靠右边放不下就换到左边。
        let left = destination.x + 48 + w > bounds.width
        let y: CGFloat = destination.y < 56 ? 14 : -49
        quietly {
            words.string = t
            words.frame = CGRect(x: 10, y: 2.5, width: w + 2, height: 16)
            plate.frame = CGRect(x: left ? -w - 35 : 24, y: y, width: w + 20, height: 22)
            plate.opacity = t.isEmpty ? 0 : 1
        }
    }

    func leave(_ g: Glide) {
        away = true
        let d = max(0.2, g.duration)
        quietly { body.position = g.to; body.opacity = 0; plate.opacity = 0 }
        body.add(keys("position", g.samples(), d), forKey: "fly")
        body.add(keys("transform.scale", [1, 0.35], d), forKey: "press")
        body.add(keys("opacity", [1, 1, 0], d, times: [0, 0.7, 1]), forKey: "fade")
    }
}
