import SwiftUI

/// 标志就是状态灯。五片花瓣依次是听、懂、做、核、成；走到哪一步，哪一片舒展开。
/// 全部交给 Core Animation：静止时不占一点处理器，也不逐帧重画。
struct Bloom: NSViewRepresentable {
    enum Mood: Equatable {
        /// 收拢着，还没展开。
        case folded
        case rest
        /// 声音越大张得越开。
        case hearing(Float)
        /// 0 听、1 懂、2 做、3 核、4 成。`busy` 时这一片会呼吸。
        case at(Int, busy: Bool)
    }

    var mood: Mood
    /// 当背景用时放淡。
    var faint = 1.0
    var voice = false

    func makeNSView(context: Context) -> BloomView { BloomView(voice: voice) }
    func updateNSView(_ v: BloomView, context: Context) {
        v.still = context.environment.accessibilityReduceMotion
        v.show(mood, faint)
    }
}

final class BloomView: NSView {
    private let petals = Petal.all.map { _ in CAShapeLayer() }
    private var mood = Bloom.Mood.folded
    private var faint = 1.0
    var still = false { didSet { if oldValue != still { pose(animated: false) } } }
    private let voice: Bool
    override var isFlipped: Bool { true }

    init(voice: Bool) {
        self.voice = voice
        super.init(frame: .zero)
        wantsLayer = true
        for (l, p) in zip(petals, Petal.all) {
            l.fillColor = NSColor(srgbRed: Double(p.hex >> 16 & 255) / 255, green: Double(p.hex >> 8 & 255) / 255, blue: Double(p.hex & 255) / 255, alpha: 1).cgColor
            if voice { l.fillColor = NSColor(srgbRed: 0.04, green: 0.16, blue: 0.34, alpha: 1).cgColor }
            l.opacity = 0
            layer?.addSublayer(l)
        }
        setAccessibilityHidden(true)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let f = Petal.fit(bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (l, p) in zip(petals, Petal.all) {
            l.path = p.path(scale: f.scale)
            l.position = f.base
            l.contentsScale = window?.backingScaleFactor ?? 2
        }
        CATransaction.commit()
        pose(animated: false)
    }

    func show(_ m: Bloom.Mood, _ f: Double) {
        guard m != mood || f != faint else { return }
        let soft = if case .hearing = m, case .hearing = mood { true } else { false }
        (mood, faint) = (m, f)
        pose(animated: true, soft: soft)
    }

    /// 花瓣朝向的平均值，开合都绕着它。
    private static let angles = Petal.all.map { atan2($0.tip.y - Petal.base.y, $0.tip.x - Petal.base.x) }.map { $0 > 0 ? $0 - 2 * .pi : $0 }
    private static let middle = angles.reduce(0, +) / CGFloat(angles.count)

    private func pose(animated: Bool, soft: Bool = false) {
        for (i, l) in petals.enumerated() {
            let p = Petal.all[i]
            var open: CGFloat = 1, size: CGFloat = 1, alpha = p.alpha, breathe = false
            switch mood {
            case .folded: (open, size, alpha) = (0.1, 0.55, 0)
            case .rest: break
            case .hearing(let v):
                let v = CGFloat(min(1, v))
                (open, size) = (1 + v * 0.10, 0.92 + v * [0.16, 0.10, 0.06, 0.10, 0.16][i])
            case .at(let k, let busy):
                if i == k { (size, alpha, breathe) = (1.08, 1, busy) } else { (size, alpha) = (i < k ? 0.94 : 0.80, i < k ? p.alpha * 0.72 : p.alpha * 0.30) }
            }
            if still { l.removeAllAnimations() }
            if voice { alpha = [0.64, 0.69, 0.78, 0.84, 0.94][i] }
            let turn = (Self.middle - Self.angles[i]) * (1 - open)
            let t = CATransform3DScale(CATransform3DMakeRotation(turn, 0, 0, 1), size, size, 1)
            let o = Float(alpha * faint)
            if animated, !still {
                let from = l.presentation() ?? l
                let s = CASpringAnimation(keyPath: "transform")
                (s.fromValue, s.toValue) = (from.transform, t)
                (s.mass, s.stiffness, s.damping) = soft ? (1, 420, 34) : (1, 150, 18)
                s.duration = s.settlingDuration
                let a = CABasicAnimation(keyPath: "opacity")
                (a.fromValue, a.toValue, a.duration) = (from.opacity, o, soft ? 0.08 : 0.35)
                if !soft {
                    for x in [s, a] as [CAAnimation] { x.beginTime = CACurrentMediaTime() + Double(i) * 0.045; x.fillMode = .backwards }
                }
                l.add(s, forKey: "turn")
                l.add(a, forKey: "fade")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            (l.transform, l.opacity) = (t, o)
            CATransaction.commit()
            l.removeAnimation(forKey: "breathe")
            if voice, !still, l.animation(forKey: "inhale") == nil {
                let a = CABasicAnimation(keyPath: "transform.rotation")
                a.fromValue = -0.045
                a.toValue = 0.045
                a.isAdditive = true
                a.duration = 1.48
                a.beginTime = CACurrentMediaTime() + Double(i) * 0.16
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                l.add(a, forKey: "inhale")
            }
            if breathe, !still {
                let b = CABasicAnimation(keyPath: "transform.scale")
                (b.fromValue, b.toValue, b.duration, b.autoreverses, b.repeatCount) = (0, -0.16, 0.62, true, .infinity)
                b.isAdditive = true
                b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                l.add(b, forKey: "breathe")
            }
        }
    }
}

extension Petal {
    /// 菜单栏图标：单色，靠透明度分出五片。
    @MainActor static func menuBar() -> NSImage {
        let img = NSImage(size: NSSize(width: 19, height: 18), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            let f = fit(r.insetBy(dx: 0.5, dy: 1).size)
            c.translateBy(x: f.base.x + 0.5, y: f.base.y + 1)
            for (p, a) in zip(all, [0.45, 0.62, 0.85, 0.62, 0.45]) {
                c.addPath(p.path(scale: f.scale))
                c.setFillColor(gray: 0, alpha: a)
                c.fillPath()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "扶摇"
        return img
    }
}
