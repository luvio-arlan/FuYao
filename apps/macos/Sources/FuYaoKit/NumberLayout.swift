import Foundation

/// Badge layout in AX coordinates. Try the leading edge, then other corners, then
/// adjacent lanes. Keep indices stable even when controls are tightly packed.
public struct NumberLayout: Sendable {
    public struct Placement: Sendable {
        public let item: ControlMarker
        public let frame: CGRect
        public let anchor: CGPoint
    }
    public let placements: [Placement]

    public init(items: [ControlMarker], screen: CGRect, size: CGFloat = 22) {
        let safe = screen.insetBy(dx: 4, dy: 4)
        var output = [Placement]()
        for item in items {
            let r = item.rect.intersection(safe)
            guard r.isUsable else { continue }
            let w = item.id < 10 ? size : size + 6, h = size
            let tip = CGPoint(x: r.minX, y: r.minY + min(h / 2, r.height / 2))
            var best = CGRect.null, minimum = CGFloat.infinity
            let points = [
                CGPoint(x: r.minX - w - 4, y: tip.y - h / 2),
                CGPoint(x: r.minX - 4, y: r.minY - h - 4),
                CGPoint(x: r.maxX + 4, y: tip.y - h / 2),
                CGPoint(x: r.minX - 4, y: r.maxY + 4),
                CGPoint(x: r.minX - w / 2, y: r.minY - h / 2),
            ]
            for lane in 0...6 {
                for (index, p) in points.enumerated() {
                    let shift = CGFloat((lane + 1)/2) * (h + 4) * (lane.isMultiple(of: 2) ? 1 : -1)
                    let x = min(max(safe.minX, p.x), safe.maxX - w)
                    let y = min(max(safe.minY, p.y + shift), safe.maxY - h)
                    let candidate = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
                    let expanded = candidate.insetBy(dx: -2, dy: -2)
                    let overlaps = output.filter { $0.frame.intersects(expanded) }.count
                    let score = CGFloat(overlaps) * 10000 + CGFloat(lane) * 28 + CGFloat(index) * 6
                        + (candidate.contains(CGPoint(x: r.midX, y: r.midY)) ? 150 : 0)
                        + max(0, abs(candidate.midX - tip.x) - 40) * 0.6
                    if score < minimum { best = candidate; minimum = score }
                }
                if minimum < 28 { break }
            }
            guard best.isUsable else { continue }
            let anchor = CGPoint(x: min(max(best.midX, r.minX), r.maxX), y: min(max(best.midY,r.minY), r.maxY))
            output.append(.init(item: item, frame: best, anchor: anchor))
        }
        placements = output
    }
}
