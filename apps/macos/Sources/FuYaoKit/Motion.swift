import CoreGraphics
import Foundation

/// 动手的节奏。
public enum Pace: String, CaseIterable, Sendable {
    case calm, even, fast
    public var title: String { switch self { case .calm: L("从容", "Slow"); case .even: L("均衡", "Balanced"); case .fast: L("快速", "Fast") } }
    /// 相对人手的用时，和单次移动的上限（秒）。
    var scale: (Double, Double) { switch self { case .calm: (1, 0.9); case .even: (0.5, 0.30); case .fast: (0.36, 0.20) } }
    /// 动作等不等指针到达。
    public var waits: Bool { self != .fast }
}

/// 指针从一处到另一处的一次移动。
///
/// 用时按 Fitts 定律：越远、目标越小，越久。路程按最小加加速度曲线走，起落都不顿；
/// 先一段主冲程到九成多，再叠一小段修正，和人手伸向目标的样子一致。路线带一点弧。
public struct Glide: Sendable {
    public let from: CGPoint, to: CGPoint
    public let duration: Double
    private let bow: CGVector

    public init(from a: CGPoint, to b: CGPoint, width w: Double, pace: Pace) {
        (from, to) = (a, b)
        let dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy)
        let (k, most) = pace.scale
        duration = d < 2 ? 0 : min(most, max(0.09, k * (0.08 + 0.11 * log2(d / max(w, 8) + 1))))
        // 弧总往上拱：和手腕转动的方向一致，也不会压住目标下面的字。
        let h = min(d * 0.09, 54), side: Double = dx >= 0 ? 1 : -1
        bow = d < 2 ? .zero : CGVector(dx: dy / d * h * side, dy: -dx / d * h * side)
    }

    /// 最小加加速度：起点终点的速度与加速度都是零。
    static func ease(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        return x * x * x * (10 + x * (6 * x - 15))
    }

    /// 走完的比例。`t` 从 0 到 1。
    public static func progress(_ t: Double) -> Double { 0.94 * ease(t / 0.78) + 0.06 * ease((t - 0.5) / 0.5) }

    public func at(_ t: Double) -> CGPoint {
        let p = Self.progress(t), arc = 4 * p * (1 - p)
        return CGPoint(x: from.x + (to.x - from.x) * p + bow.dx * arc, y: from.y + (to.y - from.y) * p + bow.dy * arc)
    }

    /// 等时间间隔的采样，交给系统的动画服务去播，应用自己不逐帧计算。
    public func samples(fps: Double = 120) -> [CGPoint] {
        let n = max(2, Int((duration * fps).rounded(.up)))
        return (0...n).map { at(Double($0) / Double(n)) }
    }
}

 
/// Count net motion inside one short gesture, never pointer coordinates or
/// total path length. A few pixels of hand tremor shouldn't cancel a task.
public struct TakeoverMovement: Sendable {
    private var start = -Double.infinity
    private var x: CGFloat = 0
    private var y: CGFloat = 0

    public init() {}

    public mutating func move(dx: CGFloat, dy: CGFloat, time: Double) -> Bool {
        guard dx.isFinite, dy.isFinite, time.isFinite else { return false }
        if time < start || time - start > 0.32 {
            start = time
            x = 0
            y = 0
        }
        x += dx
        y += dy
        return x * x + y * y >= 28 * 28
    }
}
