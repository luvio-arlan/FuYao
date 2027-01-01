import AppKit
import FuYaoKit

/// One click-through layer per occupied display, drawn once. It never takes the
/// first responder away from the field the user is about to select.
@MainActor
final class NumberOverlay {
    private var layers: [NSPanel] = []
    var reserve: ([CGRect]) -> Void = { _ in }

    func show(_ items: [ControlMarker]) {
        layers.forEach { $0.close() }
        layers.removeAll()
        var occupied: [CGRect] = []
        defer { reserve(occupied) }
        guard !items.isEmpty, let top = NSScreen.screens.first?.frame.height else { return }
        for screen in NSScreen.screens {
            let s = screen.frame
            let ax = CGRect(x: s.minX, y: top - s.maxY, width: s.width, height: s.height)
            let local = items.filter { ax.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
            guard !local.isEmpty else { continue }
            let layout = NumberLayout(items: local, screen: ax, size: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 26 : 22)
            occupied.append(contentsOf: local.map(\.rect))
            occupied.append(contentsOf: layout.placements.map(\.frame))
            let window = NSPanel(contentRect: s, styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = .popUpMenu
            window.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle, .moveToActiveSpace]
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.contentView = Badges(layout, display: ax)
            #if FUYAO_DEV
            if DevScript.quiet { DevScript.park(window) } else { window.orderFrontRegardless() }
            #else
            window.orderFrontRegardless()
            #endif
            layers.append(window)
        }
    }

    private final class Badges: NSView {
        let layout: NumberLayout
        let display: CGRect
        override var isFlipped: Bool { true }

        init(_ layout: NumberLayout, display: CGRect) {
            self.layout = layout
            self.display = display
            super.init(frame: CGRect(origin: .zero, size: display.size))
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            let blue = NSColor(srgbRed: 0.11, green: 0.29, blue: 0.84, alpha: 1)
            let violet = NSColor(srgbRed: 0.36, green: 0.19, blue: 0.68, alpha: 1)
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: -display.minX, y: -display.minY)
            for p in layout.placements {
                let rect = p.frame
                let tint = p.item.visual ? violet : blue
                let line = NSBezierPath()
                line.move(to: p.anchor)
                line.line(to: CGPoint(x: rect.midX, y: rect.midY))
                line.lineWidth = 1.5
                tint.setStroke()
                line.stroke()
                tint.setFill()
                let dot = NSBezierPath(ovalIn: CGRect(x: p.anchor.x - 2, y: p.anchor.y - 2, width: 4, height: 4))
                dot.fill()
            }
            for p in layout.placements {
                let rect = p.frame
                let tint = p.item.visual ? violet : blue
                let plate = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: NSColor.black.withAlphaComponent(0.30).cgColor)
                tint.setFill()
                plate.fill()
                context.restoreGState()
                NSColor.white.setStroke()
                plate.lineWidth = 1.5
                plate.stroke()
                let text = String(p.item.id) as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: rect.height * 0.59, weight: .bold),
                    .foregroundColor: NSColor.white
                ]
                let size = text.size(withAttributes: attrs)
                text.draw(at: CGPoint(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded()), withAttributes: attrs)
            }
        }
    }
}
