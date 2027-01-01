import AppKit
import SwiftUI

/// An edge shaped by the same five petals as the menu mark. The voice
/// envelope and the much slower idle breath live on different layers.
/// Only the compositor moves them. No timer polls the microphone.
struct VoiceAura: NSViewRepresentable {
    var level: Float
    var speaking: Bool

    func makeNSView(context: Context) -> AuraView { AuraView() }
    func updateNSView(_ view: AuraView, context: Context) {
        let env = context.environment
        view.update(level: level, speaking: speaking, still: env.accessibilityReduceMotion,
                    solid: env.colorSchemeContrast == .increased || env.accessibilityReduceTransparency)
    }
}

final class AuraView: NSView {
    private let envelope = CALayer()
    private let breath = CALayer()
    private let body = CAGradientLayer()
    private let cutout = CAShapeLayer()
    private let rim = CAShapeLayer()
    private let light = CAGradientLayer()
    private var power: CGFloat = 0
    private var speaking = false
    private var still = false
    private var solid = false
    private var size: CGSize = .zero

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(envelope)
        envelope.addSublayer(breath)
        breath.addSublayer(body)
        body.mask = cutout
        body.type = .radial
        body.startPoint = CGPoint(x: 0.52, y: 0.47)
        body.endPoint = CGPoint(x: 0.99, y: 0.95)
        body.locations = [0, 0.48, 0.83, 1]
        light.startPoint = CGPoint(x: 0.1, y: 0.85)
        light.endPoint = CGPoint(x: 0.85, y: 0.1)
        light.colors = [NSColor.white.withAlphaComponent(0.9).cgColor, NSColor.white.withAlphaComponent(0.05).cgColor,
                        NSColor.white.withAlphaComponent(0.62).cgColor]
        light.mask = rim
        rim.fillColor = nil
        rim.strokeColor = NSColor.white.cgColor
        rim.lineWidth = 1.5
        breath.addSublayer(light)
        breath.shadowColor = NSColor(srgbRed: 0.05, green: 0.2, blue: 0.44, alpha: 1).cgColor
        breath.shadowOffset = CGSize(width: 0, height: -2)
        breath.shadowRadius = 5
        breath.shadowOpacity = 0.20
        setAccessibilityHidden(true)
        tint()
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    private func tint() {
        let alpha: CGFloat = solid ? 1 : 0.92
        body.colors = [
            NSColor(srgbRed: 0.51, green: 0.80, blue: 0.99, alpha: 1).cgColor,
            NSColor(srgbRed: 0.58, green: speaking ? 0.75 : 0.87, blue: 1, alpha: alpha).cgColor,
            NSColor(srgbRed: 0.85, green: 0.94, blue: 1, alpha: solid ? 1 : 0.83).cgColor,
            NSColor(srgbRed: 0.64, green: 0.73, blue: 1, alpha: alpha).cgColor,
        ]
    }

    override func layout() {
        super.layout()
        guard bounds.size != size, bounds.width > 0, bounds.height > 0 else { return }
        size = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in [envelope, breath, body, cutout, light, rim] as [CALayer] {
            item.bounds = bounds
            item.position = CGPoint(x: bounds.midX, y: bounds.midY)
            item.contentsScale = window?.backingScaleFactor ?? 2
        }
        let path = Self.outline(in: bounds)
        cutout.path = path
        rim.path = path
        breath.shadowPath = path
        CATransaction.commit()
    }

    /// Smooth polar curve with a subtly uneven radius. Cubics share their
    /// tangent on both sides of every join, including the closing seam.
    private static func outline(in rect: CGRect) -> CGPath {
        let scale = min(rect.width, rect.height) * 0.406
        let step = CGFloat.pi / 10
        let path = CGMutablePath()
        func edge(at angle: CGFloat) -> (CGPoint, CGVector) {
            let lobe = 5 * angle - 1.0
            let radius = scale * (1 + 0.086 * cos(lobe) + 0.027 * sin(3 * angle))
            let dr = scale * (-0.430 * sin(lobe) + 0.081 * cos(3 * angle))
            let x = cos(angle), y = sin(angle)
            return (CGPoint(x: rect.midX + x * radius, y: rect.midY + y * radius),
                    CGVector(dx: (dr * x - radius * y) * step / 3, dy: (dr * y + radius * x) * step / 3))
        }
        var (p, t) = edge(at: 0)
        path.move(to: p)
        for i in 1...20 {
            let (q, u) = edge(at: step * CGFloat(i))
            path.addCurve(to: q, control1: CGPoint(x: p.x + t.dx, y: p.y + t.dy),
                          control2: CGPoint(x: q.x - u.dx, y: q.y - u.dy))
            (p, t) = (q, u)
        }
        path.closeSubpath()
        return path
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        animate()
    }

    private func animate() {
        guard window != nil, !still else { breath.removeAllAnimations(); return }
        guard breath.animation(forKey: "turn") == nil else { return }
        for (key, property, low, high, duration) in [
            ("turn", "transform.rotation", -0.18, 0.16, 3.2),
            ("breath", "transform.scale", 0.972, 1.028, 1.65)
        ] {
            let a = CABasicAnimation(keyPath: property)
            a.fromValue = low
            a.toValue = high
            a.autoreverses = true
            a.repeatCount = .infinity
            a.duration = duration
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breath.add(a, forKey: key)
        }
    }

    func update(level: Float, speaking: Bool, still: Bool, solid: Bool) {
        if self.still != still {
            self.still = still
            animate()
        }
        let next = still ? 0 : CGFloat(min(1, max(0, level)))
        let restyle = self.solid != solid || self.speaking != speaking
        guard next != power || restyle || (still && envelope.animationKeys() != nil) else { return }
        self.solid = solid
        self.speaking = speaking
        let old = envelope.presentation()?.transform ?? envelope.transform
        power = next
        let k = 1 + power * 0.105
        let transform = CATransform3DMakeScale(k, k, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if restyle { tint() }
        envelope.transform = transform
        CATransaction.commit()
        if still { envelope.removeAllAnimations(); return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = old
        a.toValue = transform
        a.duration = 0.12
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        envelope.add(a, forKey: "meter")
    }
}
