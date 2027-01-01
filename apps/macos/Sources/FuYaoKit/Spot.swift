import CoreGraphics

/// 面板停在哪。横向记比例，纵向记离屏幕顶的距离，换一块屏幕也落在相同的位置。
public struct Spot: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }

    /// 顶部居中。
    public static let home = Spot(x: 0.5, y: 32)
    private static let edge = 10.0

    /// 卡片的顶边中点。卡片变大时整块留在屏幕里，变小后回到用户放的地方。
    public func top(card: CGSize, in v: CGRect) -> CGPoint {
        let half = min(v.width / 2, card.width / 2 + Self.edge)
        let cx = max(v.minX + half, min(v.minX + x * v.width, v.maxX - half))
        let ty = min(v.maxY - Self.edge, max(v.maxY - y, v.minY + card.height + Self.edge))
        return CGPoint(x: cx, y: ty)
    }

    /// Sweep the top-center positions where coverage changes. Protect the
    /// active action first, then miss as many other occluders as possible,
    /// then minimize travel. A full-window target must never force us back
    /// over a real button. O(n²) time, O(n) space, no per-row sorting.
    public func top(card: CGSize, in screen: CGRect, avoiding targets: [CGRect], protecting action: CGRect? = nil) -> CGPoint {
        let home = top(card: card, in: screen)
        guard action != nil || !targets.isEmpty, screen.isUsable else { return home }
        let half = card.width / 2, gap = CGFloat(12)
        let left = screen.minX + Self.edge + half, right = screen.maxX - Self.edge - half
        let low = screen.minY + Self.edge + card.height, high = screen.maxY - Self.edge
        guard left <= right, low <= high else { return home }

        struct Edge {
            let x, bottom, top: CGFloat
            let delta: Int
        }
        var edges = [Edge(x: home.x, bottom: low, top: high, delta: 0)]
        var rows = Set<CGFloat>([home.y])
        func include(_ target: CGRect, weight: Int) -> Bool {
            guard target.isUsable, target.intersects(screen) else { return false }
            let visible = target.intersection(screen)
            let a = visible.minX - gap - half, b = visible.maxX + gap + half
            let c = visible.minY - gap, d = visible.maxY + gap + card.height
            guard a < right, b > left, c < high, d > low else { return false }
            edges.append(Edge(x: a, bottom: c, top: d, delta: weight))
            edges.append(Edge(x: b, bottom: c, top: d, delta: -weight))
            if c >= low { rows.insert(c) }
            if d <= high { rows.insert(d) }
            return home.x > a && home.x < b && home.y > c && home.y < d
        }
        var blocked = action.map { include($0, weight: targets.count + 1) } ?? false
        for target in targets {
            if include(target, weight: 1) { blocked = true }
        }
        guard blocked else { return home }

        // At the same x, close intervals before opening others. Touching a
        // boundary is legal since the exclusion already includes the gap.
        edges.sort { ($0.x, $0.delta) < ($1.x, $1.delta) }
        var choice = home, hits = Int.max, best = CGFloat.infinity
        for y in rows.sorted(by: >) {
            let dy = y - home.y
            if hits == 0 && dy * dy >= best { continue }
            var cost = 0
            for edge in edges {
                if edge.x > right { break }
                let active = y > edge.bottom && y < edge.top
                if active && edge.delta < 0 { cost += edge.delta }
                if edge.x >= left && cost <= hits {
                    let dx = edge.x - home.x, distance = dx * dx + dy * dy
                    if cost < hits || distance < best {
                        choice = CGPoint(x: edge.x, y: y)
                        hits = cost
                        best = distance
                    }
                }
                if active && edge.delta > 0 { cost += edge.delta }
            }
        }
        return choice
    }

    /// 用户把卡片拖到了这里。
    public init(top p: CGPoint, in v: CGRect) { self.init(x: (p.x - v.minX) / max(v.width, 1), y: v.maxY - p.y) }
}
