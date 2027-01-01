import AppKit
import SwiftUI

/// Movement is reserved for a real wait. Fast actions finish before the
/// reflection fades in. Core Animation owns the loop; no per-frame layout.
struct ActivityEdge: NSViewRepresentable {
    func makeNSView(context: Context) -> ReflectionView { ReflectionView() }
    func updateNSView(_ view: ReflectionView, context: Context) {}
}

final class ReflectionView: NSView {
    private let outline = CAShapeLayer()
    private let sheen = CAGradientLayer()
    private var painted: CGSize = .zero

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.mask = outline
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1.4
        layer?.addSublayer(sheen)
        sheen.startPoint = .init(x: 0, y: 0.5)
        sheen.endPoint = .init(x: 1, y: 0.5)
        let ice = NSColor(srgbRed: 0.16, green: 0.75, blue: 1, alpha: 0.85)
        let iris = NSColor(srgbRed: 0.47, green: 0.46, blue: 0.99, alpha: 0.76)
        sheen.colors = [ice.withAlphaComponent(0).cgColor, ice.cgColor,
                        NSColor.white.withAlphaComponent(0.9).cgColor, iris.cgColor,
                        iris.withAlphaComponent(0).cgColor]
        sheen.locations = [0.28, 0.434, 0.508, 0.58, 0.72]
        let enter = CABasicAnimation(keyPath: "opacity")
        enter.fromValue = 0
        enter.toValue = 1
        enter.beginTime = CACurrentMediaTime() + 0.26
        enter.duration = 0.32
        enter.fillMode = .backwards
        sheen.add(enter, forKey: "arrival")
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard bounds.size != painted, bounds.width > 1, bounds.height > 1 else { return }
        painted = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let edge = bounds.insetBy(dx: 0.75, dy: 0.75)
        outline.frame = bounds
        outline.path = CGPath(roundedRect: edge, cornerWidth: edge.height / 2, cornerHeight: edge.height / 2, transform: nil)
        sheen.frame = bounds.insetBy(dx: -bounds.width, dy: 0)
        CATransaction.commit()
        let travel = CABasicAnimation(keyPath: "transform.translation.x")
        travel.fromValue = -bounds.width * 0.54
        travel.toValue = bounds.width * 0.54
        travel.duration = 2.35
        travel.autoreverses = true
        travel.repeatCount = .infinity
        travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sheen.add(travel, forKey: "travel")
    }
}
