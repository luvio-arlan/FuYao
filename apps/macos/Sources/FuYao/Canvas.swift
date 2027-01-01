import AppKit
import FuYaoKit
import SwiftUI

/// 屏幕上的画板。整块屏幕透明、点得穿，只画，不接鼠标，也不看屏幕。
/// 每一笔都像手写：笔尖先走，粗细跟着变；改颜色、挪位置时原来那一笔直接变过去。
@MainActor
final class CanvasOverlay {
    private var window: NSPanel?
    private var board: CanvasBoard?
    /// 笔尖忙到什么时候。后一笔等前一笔，像同一只手在画。
    private var busyUntil = 0.0
    private var closing: Task<Void, Never>?
    var number: Int { window?.windowNumber ?? 0 }
    var isEmpty: Bool { board?.isEmpty ?? true }
    /// 画到屏幕上的哪里，屏幕坐标，左下角为原点。
    var inked: CGRect? {
        guard let window, let r = board?.inked else { return nil }
        return r.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
    }

    /// 已经有画时一直用那块屏幕，不然新的一笔会和旧的错开。
    private var screen: NSScreen? {
        if let window, !isEmpty, let s = NSScreen.screens.first(where: { $0.frame == window.frame }) { return s }
        let at = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(at) } ?? NSScreen.main
    }

    /// 模型说的坐标以画布为单位；这里给出它和屏幕（左上角为原点）的换算。
    func frame() -> SketchFrame {
        guard let s = screen, let top = NSScreen.screens.first?.frame.height else { return SketchFrame(screen: CGDisplayBounds(CGMainDisplayID())) }
        return SketchFrame(screen: CGRect(x: s.frame.minX, y: top - s.frame.maxY, width: s.frame.width, height: s.frame.height))
    }

    func apply(_ change: Sketchpad.Change) -> Bool {
        switch change {
        case .draw(let sketch, let redraw):
            guard let board = open() else { return false }
            let now = CACurrentMediaTime()
            // 积压太多就加快，不让用户等着看完。
            let wait = redraw ? max(0, busyUntil - now) : 0
            let took = board.draw(sketch, redraw: redraw, after: wait, hurry: wait > 2.4 ? 2.2 : wait > 1 ? 1.5 : 1)
            if redraw { busyUntil = now + wait + took * 0.82 }
            return true
        case .remove(let ids):
            board?.remove(ids)
            if isEmpty { busyUntil = 0; closeLater() }
            return true
        }
    }

    private func open() -> CanvasBoard? {
        closing?.cancel()
        guard let screen else { return nil }
        if let window, let board, window.frame == screen.frame { show(window); return board }
        window?.close()
        let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.hidesOnDeactivate = false
        // 压在应用上面、面板下面：画得再大，也挡不住停止键。
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        let b = CanvasBoard(frame: CGRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor)
        w.contentView = b
        show(w)
        (window, board) = (w, b)
        return b
    }

    private func show(_ w: NSWindow) {
        #if FUYAO_DEV
        if DevScript.quiet { DevScript.park(w); return }
        #endif
        w.orderFrontRegardless()
    }

    private func closeLater() {
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, self.isEmpty else { return }
            self.window?.close()
            (self.window, self.board) = (nil, nil)
        }
    }
}

@MainActor
final class CanvasBoard: NSView {
    private enum Piece { case stroke(StrokePiece), note(NoteHost) }
    private var pieces: [UUID: Piece] = [:]
    private var order: [UUID: CGRect] = [:]
    private let fit: SketchFrame
    private let pixels: CGFloat
    override var isFlipped: Bool { true }
    var isEmpty: Bool { pieces.isEmpty }

    init(frame: CGRect, scale: CGFloat) {
        fit = SketchFrame(screen: CGRect(origin: .zero, size: frame.size))
        pixels = scale
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityHidden(true)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { nil }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// 所有画加起来占的地方，窗口坐标，左下角为原点。
    var inked: CGRect? {
        let all = order.values.reduce(CGRect.null) { $0.union($1) }
        guard !all.isNull else { return nil }
        return CGRect(x: all.minX, y: bounds.height - all.maxY, width: all.width, height: all.height)
    }

    /// 返回这一笔要画多久。
    func draw(_ s: Sketch, redraw: Bool, after: Double, hurry: Double) -> Double {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let color = Paint.color(s.color)
        let b = s.bounds
        let a = fit.point(b.origin), z = fit.point(CGPoint(x: b.maxX, y: b.maxY))
        order[s.id] = CGRect(x: a.x, y: a.y, width: z.x - a.x, height: z.y - a.y)
        if s.shape == .text {
            let size = s.size * fit.scale
            if case .note(let host)? = pieces[s.id], !redraw {
                host.update(text: s.text, size: size, color: color, at: fit.point(s.center), still: still)
                return 0.3
            }
            drop(s.id, fast: true)
            let host = NoteHost(text: s.text, size: size, color: color, at: fit.point(s.center), widest: bounds.width * 0.72)
            addSubview(host)
            pieces[s.id] = .note(host)
            return host.write(after: after, hurry: hurry, still: still)
        }
        let lines = s.strokes.map { $0.map(fit.point) }
        let width = Self.width(for: order[s.id]!.size)
        if case .stroke(let piece)? = pieces[s.id], !redraw {
            piece.morph(to: lines, width: width, color: color, still: still)
            return 0.4
        }
        drop(s.id, fast: true)
        let piece = StrokePiece(lines, width: width, color: color, pixels: pixels)
        layer?.addSublayer(piece.root)
        pieces[s.id] = .stroke(piece)
        return piece.write(after: after, hurry: hurry, still: still)
    }

    func remove(_ ids: [UUID]) { for id in ids { drop(id, fast: false) } }

    private func drop(_ id: UUID, fast: Bool) {
        order[id] = nil
        switch pieces.removeValue(forKey: id) {
        case .stroke(let p): p.erase(fast: fast)
        case .note(let n): n.erase(fast: fast)
        case nil: break
        }
    }

    private static func width(for size: CGSize) -> CGFloat { min(18, max(5, 4.2 + hypot(size.width, size.height) * 0.022)) }
}

/// 颜色名到屏幕上的颜色。白底黑底上都看得清，和标志是同一族。
enum Paint {
    static func color(_ name: String) -> NSColor {
        if name.hasPrefix("#"), name.count == 7, let v = UInt32(name.dropFirst(), radix: 16) { return rgb(v) }
        return rgb(table[name.lowercased()] ?? 0x2F6BFF)
    }
    private static let table: [String: UInt32] = [
        "red": 0xFF4B5C, "pink": 0xFF6FA5, "orange": 0xFF8A3D, "yellow": 0xFFC21A, "green": 0x22B573, "teal": 0x17B3B0,
        "cyan": 0x22B8E6, "blue": 0x2F6BFF, "purple": 0x8A5BFF, "brown": 0xA66A3F, "gray": 0x7C8495, "grey": 0x7C8495,
        "white": 0xFFFFFF, "black": 0x22252E, "ink": 0x22252E,
    ]
    private static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}

/// 一幅画里的一样东西：几笔带粗细的墨迹，各自由一条跟着笔尖走的遮罩露出来。
@MainActor
private final class StrokePiece {
    private struct Line { let ink = CAShapeLayer(), veil = CAShapeLayer(); var points: [CGPoint] }
    let root = CALayer()
    private var lines: [Line] = []
    private let tip = CALayer()
    private var width: CGFloat

    init(_ strokes: [[CGPoint]], width: CGFloat, color: NSColor, pixels: CGFloat) {
        self.width = width
        root.shadowColor = NSColor(srgbRed: 0.07, green: 0.12, blue: 0.25, alpha: 1).cgColor
        (root.shadowOpacity, root.shadowRadius, root.shadowOffset) = (0.22, 5, CGSize(width: 0, height: 2))
        for s in strokes {
            let l = Line(points: s)
            l.ink.path = Self.ribbon(s, width)
            l.ink.fillColor = color.cgColor
            l.ink.contentsScale = pixels
            l.veil.path = Self.spine(s)
            (l.veil.fillColor, l.veil.strokeColor) = (nil, NSColor.black.cgColor)
            l.veil.lineWidth = width * 2.6
            (l.veil.lineCap, l.veil.lineJoin) = (.round, .round)
            l.ink.mask = l.veil
            root.addSublayer(l.ink)
            lines.append(l)
        }
        let d = width * 1.9
        tip.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        tip.cornerRadius = d / 2
        tip.backgroundColor = color.cgColor
        tip.borderColor = NSColor.white.cgColor
        tip.borderWidth = max(1.5, width * 0.28)
        tip.opacity = 0
        root.addSublayer(tip)
    }

    func write(after: Double, hurry: Double, still: Bool) -> Double {
        if still {
            let fade = CABasicAnimation(keyPath: "opacity")
            (fade.fromValue, fade.duration) = (0, 0.2)
            root.add(fade, forKey: "in")
            return 0.2
        }
        let lengths = lines.map { Self.length($0.points) }
        let total = max(1, lengths.reduce(0, +))
        // 长的画得快一点：一笔爱心约一秒，满屏的画也不超过三秒。
        let duration = min(2.8, max(0.28, 0.24 + pow(Double(total) / 1000, 0.72) * 0.72)) / hurry
        let lift = lines.count > 1 ? min(0.09, duration * 0.3 / Double(lines.count - 1)) : 0
        let start = CACurrentMediaTime() + after
        var at = 0.0
        for (l, len) in zip(lines, lengths) {
            let d = max(0.05, (duration - lift * Double(lines.count - 1)) * Double(len / total))
            let a = CABasicAnimation(keyPath: "strokeEnd")
            (a.fromValue, a.toValue, a.duration, a.beginTime, a.fillMode) = (0, 1, d, start + at, .backwards)
            a.timingFunction = Self.hand
            l.veil.add(a, forKey: "write")
            // 起笔前连圆头都不该露出来。
            let hide = CABasicAnimation(keyPath: "opacity")
            (hide.fromValue, hide.toValue, hide.duration, hide.beginTime, hide.fillMode) = (0, 1, 0.01, start + at, .backwards)
            l.ink.add(hide, forKey: "start")
            let move = CAKeyframeAnimation(keyPath: "position")
            (move.path, move.duration, move.beginTime, move.calculationMode) = (Self.spine(l.points), d, start + at, .paced)
            (move.timingFunctions, move.fillMode) = (nil, .removed)
            move.timingFunction = Self.hand
            tip.add(move, forKey: "move\(at)")
            at += d + lift
        }
        let show = CAKeyframeAnimation(keyPath: "opacity")
        (show.values, show.keyTimes, show.duration, show.beginTime) = ([0, 1, 1, 0], [0, 0.04, 0.95, 1], at + 0.12, start)
        tip.add(show, forKey: "show")
        // 收笔时整幅轻轻一弹，像落定。
        let c = center
        let settle = CAKeyframeAnimation(keyPath: "transform")
        settle.values = [1.0, 1.035, 1.0].map { k in NSValue(caTransform3D: Self.about(c, CGFloat(k))) }
        (settle.keyTimes, settle.duration, settle.beginTime) = ([0, 0.4, 1], 0.34, start + at - 0.02)
        settle.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        root.add(settle, forKey: "settle")
        return at
    }

    func morph(to strokes: [[CGPoint]], width: CGFloat, color: NSColor, still: Bool) {
        guard strokes.count == lines.count else { return }
        let time = CAMediaTimingFunction(controlPoints: 0.3, 1.25, 0.5, 1)
        func change(_ layer: CALayer, _ key: String, to value: Any?) {
            if !still {
                let a = CABasicAnimation(keyPath: key)
                a.fromValue = (layer.presentation() ?? layer).value(forKeyPath: key)
                (a.toValue, a.duration) = (value, 0.42)
                a.timingFunction = key == "fillColor" ? CAMediaTimingFunction(name: .easeInEaseOut) : time
                layer.add(a, forKey: "morph." + key)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.setValue(value, forKeyPath: key)
            CATransaction.commit()
        }
        for i in lines.indices {
            lines[i].points = strokes[i]
            change(lines[i].ink, "path", to: Self.ribbon(strokes[i], width))
            change(lines[i].ink, "fillColor", to: color.cgColor)
            change(lines[i].veil, "path", to: Self.spine(strokes[i]))
            change(lines[i].veil, "lineWidth", to: width * 2.6)
        }
        tip.backgroundColor = color.cgColor
        self.width = width
    }

    func erase(fast: Bool) {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let time = fast ? 0.14 : still ? 0.16 : 0.36
        tip.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [root] in MainActor.assumeIsolated { root.removeFromSuperlayer() } }
        if !fast, !still {
            // 顺着笔画从头收走。
            for l in lines {
                let a = CABasicAnimation(keyPath: "strokeStart")
                (a.fromValue, a.toValue, a.duration, a.fillMode, a.isRemovedOnCompletion) = (0, 1, time, .forwards, false)
                a.timingFunction = CAMediaTimingFunction(name: .easeIn)
                l.veil.add(a, forKey: "erase")
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration, fade.fillMode, fade.isRemovedOnCompletion) = (1, 0, time, .forwards, false)
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        root.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    private var center: CGPoint {
        let box = lines.reduce(CGRect.null) { $0.union($1.ink.path?.boundingBoxOfPath ?? .null) }
        return box.isNull ? .zero : CGPoint(x: box.midX, y: box.midY)
    }

    private static let hand = CAMediaTimingFunction(controlPoints: 0.34, 0.06, 0.24, 1)
    private static func about(_ c: CGPoint, _ k: CGFloat) -> CATransform3D {
        CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(c.x, c.y, 0), k, k, 1), -c.x, -c.y, 0)
    }
    private static func length(_ p: [CGPoint]) -> CGFloat { zip(p, p.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } }

    static func spine(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: p)
        return path
    }

    /// 两头收细、中间饱满，再带一点缓慢起伏，就不像尺子画的。
    /// 每一小段是一个四边形，关节处垫一个圆；方向一致，叠在一起不会打洞。
    static func ribbon(_ p: [CGPoint], _ width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard p.count > 1 else { return path }
        var run: [CGFloat] = [0]
        for (a, b) in zip(p, p.dropFirst()) { run.append(run.last! + hypot(b.x - a.x, b.y - a.y)) }
        let total = max(1, run.last!)
        let ends = min(total * 0.24, width * 7)
        func half(_ i: Int) -> CGFloat {
            let s = run[i]
            let taper = min(1, 0.42 + 0.58 * sin(min(1, min(s, total - s) / ends) * .pi / 2))
            let wave = 1 + 0.13 * sin(s / total * 8.3 + 0.7) + 0.05 * sin(s / total * 21)
            return width / 2 * taper * wave
        }
        for i in p.indices {
            let r = half(i)
            path.addEllipse(in: CGRect(x: p[i].x - r, y: p[i].y - r, width: 2 * r, height: 2 * r))
            guard i + 1 < p.count else { break }
            let q = p[i + 1], k = half(i + 1), d = max(0.001, hypot(q.x - p[i].x, q.y - p[i].y))
            let n = CGVector(dx: -(q.y - p[i].y) / d, dy: (q.x - p[i].x) / d)
            path.move(to: CGPoint(x: p[i].x - n.dx * r, y: p[i].y - n.dy * r))
            path.addLine(to: CGPoint(x: q.x - n.dx * k, y: q.y - n.dy * k))
            path.addLine(to: CGPoint(x: q.x + n.dx * k, y: q.y + n.dy * k))
            path.addLine(to: CGPoint(x: p[i].x + n.dx * r, y: p[i].y + n.dy * r))
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - 写在屏幕上的字

@MainActor @Observable
private final class NoteModel {
    var text: String
    var size: CGFloat
    var color: NSColor
    var shown = 0
    var visible = false
    var leaving = false
    init(_ text: String, _ size: CGFloat, _ color: NSColor) { (self.text, self.size, self.color) = (text, size, color) }
}

/// 一张浅色玻璃小条，字一个一个出来，右边跟着笔尖。
@MainActor
private final class NoteHost: NSView {
    private let model: NoteModel
    private let host: NSHostingView<NoteView>
    private var typing: Task<Void, Never>?
    override var isFlipped: Bool { true }

    init(text: String, size: CGFloat, color: NSColor, at: CGPoint, widest: CGFloat) {
        model = NoteModel(text, size, color)
        host = NSHostingView(rootView: NoteView(model: model, widest: widest))
        host.sizingOptions = []
        super.init(frame: .zero)
        addSubview(host)
        place(at, widest)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { nil }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    private func place(_ p: CGPoint, _ widest: CGFloat) {
        let box = CGSize(width: widest + 80, height: max(180, model.size * 12))
        frame = CGRect(x: p.x - box.width / 2, y: p.y - box.height / 2, width: box.width, height: box.height)
        host.frame = bounds
    }

    func write(after: Double, hurry: Double, still: Bool) -> Double {
        let count = model.text.count
        if still {
            (model.shown, model.visible) = (count, true)
            return 0.1
        }
        let step = min(0.055, max(0.014, 1.5 / Double(max(1, count)))) / hurry
        typing = Task { [model] in
            try? await Task.sleep(for: .seconds(after))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) { model.visible = true }
            try? await Task.sleep(for: .milliseconds(110))
            while !Task.isCancelled, model.shown < model.text.count {
                withAnimation(.easeOut(duration: 0.14)) { model.shown += 1 }
                try? await Task.sleep(for: .seconds(step))
            }
        }
        return 0.11 + step * Double(count)
    }

    func update(text: String, size: CGFloat, color: NSColor, at: CGPoint, still: Bool) {
        typing?.cancel()
        withAnimation(still ? nil : .spring(response: 0.38, dampingFraction: 0.8)) {
            (model.text, model.size, model.color, model.shown, model.visible) = (text, size, color, text.count, true)
        }
        let box = frame.size
        let origin = CGPoint(x: at.x - box.width / 2, y: at.y - box.height / 2)
        if still { setFrameOrigin(origin) } else {
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.34
                $0.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.2, 0.5, 1)
                animator().setFrameOrigin(origin)
            }
        }
    }

    func erase(fast: Bool) {
        typing?.cancel()
        withAnimation(.easeIn(duration: fast ? 0.12 : 0.24)) { model.leaving = true }
        Task { [self] in
            try? await Task.sleep(for: .milliseconds(300))
            removeFromSuperview()
        }
    }
}

private struct NoteView: View {
    let model: NoteModel
    let widest: CGFloat

    var body: some View {
        let size = model.size
        HStack(alignment: .lastTextBaseline, spacing: size * 0.16) {
            Text(verbatim: String(model.text.prefix(model.shown)))
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(nsColor: model.color))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            if model.shown < model.text.count {
                Circle().fill(Color(nsColor: model.color)).frame(width: size * 0.34, height: size * 0.34)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, size * 0.62).padding(.vertical, size * 0.34)
        .glass(min(size * 0.95, 34), milk: 0.93, lift: 0.9)
        .frame(maxWidth: widest)
        .scaleEffect(model.leaving ? 0.9 : model.visible ? 1 : 0.6)
        .opacity(model.leaving || !model.visible ? 0 : 1)
        .blur(radius: model.leaving ? 6 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 字的颜色由用户定，底色就得固定成浅的，深色模式里也一样看得清。
        .environment(\.colorScheme, model.color.brightnessComponent > 0.97 && model.color.saturationComponent < 0.05 ? .dark : .light)
    }
}
