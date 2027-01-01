import Foundation

/// All times are monotonic seconds. A returned deadline replaces the pending
/// one. nil on a notification means the existing read is already early enough.
public struct GuideCadence: Sendable {
    private var pending: TimeInterval?
    private var last: TimeInterval?
    private var cost: TimeInterval = 0
    private var tail: TimeInterval = 0

    public init() {}

    private func earliest(_ now: TimeInterval, hz: Int) -> TimeInterval {
        guard let last else { return now }
        let frames = Double(min(120, hz > 0 ? max(30, hz) : 60))
        return max(now, last + max(1 / frames, 4 * cost))
    }

    public mutating func notify(at now: TimeInterval, hz: Int) -> TimeInterval? {
        guard now.isFinite else { return nil }
        tail = now + 0.055
        let next = earliest(now, hz: hz)
        if let pending, pending <= next { return nil }
        pending = next
        return next
    }

    /// Keep up briefly with moving targets. If an early read saw no change,
    /// check once after the provider has had time to publish its new bounds.
    public mutating func finished(start: TimeInterval, end: TimeInterval, moved: Bool,
                                  hz: Int) -> TimeInterval? {
        pending = nil
        guard start.isFinite, end.isFinite, end >= start else { return nil }
        last = start
        cost = max(end - start, cost / 2)
        guard start < tail else { return nil }
        let next = earliest(moved ? end : max(end, tail), hz: hz)
        pending = next
        return next
    }
}

/// AX coordinates throughout. Negative origins and a display above the main one
/// are valid. Renderers convert the extent to native window coordinates once.
public struct GuidePlacement: Sendable {
    public let ring: CGRect
    public let tag: CGRect
    public let start: CGPoint
    public let control: CGPoint
    public let tip: CGPoint
    public let extent: CGRect

    /// The panel may move without replacing the drawing only if its entire
    /// local path is unchanged. Screen clipping and caption rounding matter.
    public func sameDrawing(as drawn: Self) -> Bool {
        let dx = extent.minX - drawn.extent.minX
        let dy = extent.minY - drawn.extent.minY
        func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + dx, y: point.y + dy) }
        return extent.size == drawn.extent.size
            && ring == drawn.ring.offsetBy(dx: dx, dy: dy)
            && tag == drawn.tag.offsetBy(dx: dx, dy: dy)
            && start == moved(drawn.start) && control == moved(drawn.control) && tip == moved(drawn.tip)
    }

    public init?(target: CGRect, label: CGSize, screen: CGRect, avoiding obstacles: [CGRect] = []) {
        guard screen.isUsable, target.isUsable, !target.isInfinite, !screen.isInfinite,
              screen.width >= 120, screen.height >= 80, label.width.isFinite, label.height.isFinite else { return nil }
        let visible = target.intersection(screen)
        guard visible.isUsable else { return nil }
        let box = visible.insetBy(dx: -5, dy: -5).intersection(screen.insetBy(dx: 2, dy: 2))
        guard box.isUsable else { return nil }
        let safe = screen.insetBy(dx: 10, dy: 10)
        let w = min(safe.width, max(28, label.width)), h = min(safe.height, max(26, label.height))
        var best: (score: CGFloat, tag: CGRect, start: CGPoint, tip: CGPoint)?
        let horizontal = box.width > 2.2 * box.height
        let preferred = horizontal ? [0, 1, 2, 3] : [2, 3, 0, 1]
        // Survey near and far lanes in all four directions. Project the arrow
        // onto a straight edge of the ring so the point never overlaps a label.
        for gap: CGFloat in [36, 64, 98] {
            for (rank, side) in preferred.enumerated() {
                let vertical = side < 2
                let d = CGFloat(side.isMultiple(of: 2) ? 1 : -1)
                let reach = min(vertical ? w * 0.5 : h, 60)
                candidate: for shift in [reach, -reach, 0, 2.4 * reach, -2.4 * reach] {
                    let x = box.midX + (vertical ? shift : d * (box.width / 2 + gap + w / 2))
                    let y = box.midY + (vertical ? d * (box.height / 2 + gap + h / 2) : shift)
                    let b = CGRect(x: min(max(safe.minX, (x - w / 2).rounded()), safe.maxX - w),
                                   y: min(max(safe.minY, (y - h / 2).rounded()), safe.maxY - h),
                                   width: w, height: h)
                    let a = CGPoint(x: b.midX - (vertical ? 0 : d * w / 2), y: b.midY - (vertical ? d * h / 2 : 0))
                    let t = CGPoint(x: box.midX + (vertical ? 0 : d * (box.width / 2 + 5)),
                                    y: box.midY + (vertical ? d * (box.height / 2 + 5) : 0))
                    let span = d * (vertical ? a.y - t.y : a.x - t.x)
                    guard span >= 12, !box.intersects(b) else { continue }
                    let distance: CGFloat = hypot(a.x - t.x, a.y - t.y)
                    let delta: CGFloat = abs(shift) == reach ? 0 : 16
                    var score = distance * 0.45 + CGFloat(rank * 8) + delta + gap * 0.6
                    if let best, score >= best.score { continue }
                    let corridor = CGRect(x: min(a.x, t.x), y: min(a.y, t.y),
                                          width: abs(a.x - t.x), height: abs(a.y - t.y)).insetBy(dx: -4, dy: -4)
                    for o in obstacles {
                        if o.insetBy(dx: -6, dy: -6).intersects(b) { continue candidate }
                        if corridor.intersects(o) { score += 90 }
                    }
                    if score < (best?.score ?? .infinity) { best = (score, b, a, t) }
                }
            }
        }
        // A viewport-sized element has no visible exterior. Never place a
        // misleading caption over its center or on an unrelated monitor.
        guard let chosen = best else { return nil }
        let a = chosen.start, t = chosen.tip
        let mid = CGPoint(x: (a.x + t.x) / 2, y: (a.y + t.y) / 2)
        let curve = CGPoint(x: mid.x + (a.y - t.y) * 0.23, y: mid.y - (a.x - t.x) * 0.23)
        ring = box
        tag = chosen.tag
        start = a
        tip = t
        control = curve
        extent = box.union(chosen.tag).union(CGRect(origin: curve, size: .init(width: 1, height: 1)))
            .insetBy(dx: -14, dy: -14).integral.intersection(screen)
    }
}
