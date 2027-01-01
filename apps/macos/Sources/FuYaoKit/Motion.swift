import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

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
    private let bow, initial: CGPoint
    private let brake: Double

    public init(from a: CGPoint, to b: CGPoint, width w: Double, pace: Pace, velocity: CGPoint = .zero, screen: CGRect? = nil) {
        (from, to) = (a, b)
        let dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy)
        let (k, most) = pace.scale
        duration = d < 2 ? 0 : min(most, max(0.09, k * (0.08 + 0.11 * log2(d / max(w, 8) + 1))))
        // The quadratic control point is midpoint + 2 * bow. Keep its
        // whole convex hull on the screen. Reverse or flatten near an edge.
        let h = min(d * 0.09,54), side: Double = dx >= 0 ? 1 : -1
        let mid = CGPoint(x:a.x+dx/2,y:a.y+dy/2)
        var curve = d < 2 ? CGPoint.zero : CGPoint(x:-dy/d*h*side,y:dx/d*h*side)
        func control(_ c: CGPoint) -> CGPoint { CGPoint(x:mid.x+2*c.x,y:mid.y+2*c.y) }
        if let screen, !screen.contains(control(curve)) {
            curve = CGPoint(x:-curve.x,y:-curve.y)
            if !screen.contains(control(curve)) { curve = .zero }
        }
        bow = curve

        // The carry polynomial peaks at 16/81. Shorten its duration to
        // bound displacement on sharp or high-speed turns, including edges.
        let speed = hypot(velocity.x,velocity.y)
        var limit = min(40, d * 0.18)
        if let screen {
            for p in [a,control(curve),b] {
                if velocity.x != 0 { limit = min(limit, velocity.x > 0 ? screen.maxX-p.x : p.x-screen.minX) }
                if velocity.y != 0 { limit = min(limit, velocity.y > 0 ? screen.maxY-p.y : p.y-screen.minY) }
            }
        }
        initial = limit > 0 && speed.isFinite && speed > 0 && duration > 0 ? velocity : .zero
        brake = initial == .zero ? 0 : min(duration,limit * 5 / speed)
    }

    /// 最小加加速度：起点终点的速度与加速度都是零。
    static func ease(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        return x * x * x * (10 + x * (6 * x - 15))
    }

    /// 走完的比例。`t` 从 0 到 1。
    public static func progress(_ t: Double) -> Double { 0.94 * ease(t / 0.78) + 0.06 * ease((t - 0.5) / 0.5) }

    public func at(_ t: Double) -> CGPoint {
        guard t > 0 else { return from }
        guard t < 1 else { return to }
        let p = Self.progress(t), arc = 4 * p * (1 - p)
        let u = brake > 0 ? min(1, t * duration / brake) : 1
        let carry = brake * u * (1-u) * (1-u) * (1-u) * (1+3*u)
        return CGPoint(x: from.x + (to.x - from.x) * p + bow.x * arc + initial.x * carry,
                       y: from.y + (to.y - from.y) * p + bow.y * arc + initial.y * carry)
    }

    /// Position derivative in screen points per second, including the turn.
    func velocity(at t: Double) -> CGPoint {
        guard duration > 0, t >= 0, t < 1 else { return .zero }
        func derivative(_ x: Double) -> Double { x <= 0 || x >= 1 ? 0 : 30*x*x*(1-x)*(1-x) }
        let rate = (0.94 * derivative(t/0.78) / 0.78 + 0.06 * derivative((t-0.5)/0.5) / 0.5) / duration
        let bend = 4 * (1 - 2 * Self.progress(t))
        let u = brake > 0 ? min(1, t * duration / brake) : 1
        let coast = (1-u) * (1-u) * (1+2*u-15*u*u)
        return CGPoint(x: ((to.x-from.x) + bow.x * bend) * rate + initial.x * coast,
                       y: ((to.y-from.y) + bow.y * bend) * rate + initial.y * coast)
    }

    /// 等时间间隔的采样，交给系统的动画服务去播，应用自己不逐帧计算。
    public func samples(fps: Double = 120) -> [CGPoint] {
        let n = max(2, Int((duration * (fps.isFinite ? min(240,max(1,fps)) : 120)).rounded(.up)))
        return (0...n).map { at(Double($0) / Double(n)) }
    }
}

/// One visual track. Never queues an old destination behind a newer one.
/// A result can acknowledge its own presentation exactly once.
public struct PointerMotion: Sendable {
    public struct Flight: Sendable {
        public let glide: Glide
        public let began, duration, wait: Double

        fileprivate func sample(_ now: Double) -> (CGPoint, CGPoint) {
            let t = duration > 0 ? (now - began) / duration : 1
            let v = glide.velocity(at:t)
            let scale = duration > 0 ? glide.duration / duration : 0
            return (glide.at(t), CGPoint(x:v.x * scale, y:v.y * scale))
        }
    }

    public enum Response: Equatable, Sendable {
        case ignore, dismiss, mark(after: Double)
    }

    private var flight: Flight?
    private var pending: UUID?
    public init() {}

    public mutating func move(_ id: UUID?, from origin: CGPoint, presented: CGPoint?, to end: CGPoint,
                              width: Double, pace: Pace, reversible: Bool, still: Bool, now: Double, screen: CGRect? = nil) -> Flight {
        let (position, velocity) = flight?.sample(now) ?? (origin, .zero)
        let start = flight == nil ? position : (presented ?? position)
        let g = Glide(from:still ? end : start, to:end, width:width, pace:pace, velocity:velocity, screen:screen)
        let wait = pace.waits && !(pace == .even && reversible) ? g.duration : 0
        let next = Flight(glide:g, began:now, duration:g.duration, wait:wait)
        pending = id
        flight = next
        return next
    }

    public mutating func response(to id: UUID, verified: Bool, now: Double) -> Response {
        guard id == pending, let flight else { return .ignore }
        pending = nil
        guard verified else { return .dismiss }
        return .mark(after:min(flight.duration, max(0, flight.began + flight.duration - now)))
    }

    public mutating func depart(presented: CGPoint?, home: CGPoint?, now: Double, screen: CGRect? = nil) -> Flight? {
        pending = nil
        guard let (point,velocity) = flight?.sample(now) else { return nil }
        let start = presented ?? point
        let glide = Glide(from:start,to:home ?? start,width:40,pace:.even,velocity:velocity,screen:screen)
        flight = Flight(glide:glide,began:now,duration:max(0.2,glide.duration),wait:0)
        return flight
    }
}

/// Coordinates are in the display's AppKit space. Keep the destination and
/// arrowhead readable. If no adjacent position fits, omit the caption.
public enum PointerLabel {
    public static func frame(size: CGSize, tip: CGPoint, target: CGRect?, screen: CGRect) -> CGRect? {
        let safe = screen.insetBy(dx:6,dy:6)
        let w = size.width, h = size.height
        guard w > 0, h > 0, w <= safe.width, h <= safe.height, screen.contains(tip) else { return nil }
        let arrow = PointerArrow(tip:tip,screen:screen).frame
        let keep = target.map { arrow.union($0.insetBy(dx:-5,dy:-5)) } ?? arrow
        let left = min(safe.maxX-w,max(safe.minX,tip.x - w/2))
        let low = min(safe.maxY-h,max(safe.minY,tip.y - h/2))
        let candidates = [
            CGRect(x:left,y:keep.minY-h-6,width:w,height:h),
            CGRect(x:left,y:keep.maxY+6,width:w,height:h),
            CGRect(x:keep.maxX+6,y:low,width:w,height:h),
            CGRect(x:keep.minX-6-w,y:low,width:w,height:h)
        ]
        return candidates.filter { safe.contains($0) && !$0.intersects(keep) }.min { a,b in
            hypot(a.midX-tip.x,a.midY-tip.y) < hypot(b.midX-tip.x,b.midY-tip.y)
        }
    }
}

/// Select the display by the intended tip in global AppKit coordinates,
/// then clip the outline and translate both into the overlay's local space.
public struct PointerPlacement: Sendable {
    public let display: Int
    public let aim: CGPoint
    public let box: CGRect

    public init?(rect: CGRect, typing: Bool, displays: [CGRect]) {
        guard !rect.isEmpty, !rect.isInfinite,
              [rect.minX,rect.minY,rect.maxX,rect.maxY].allSatisfy(\.isFinite) else { return nil }
        let p = CGPoint(x:typing ? rect.minX + min(26,rect.width/2) : rect.midX,y:rect.midY)
        guard let i = displays.firstIndex(where: { $0.contains(p) }) else { return nil }
        let screen = displays[i]
        display = i
        aim = CGPoint(x:p.x-screen.minX,y:p.y-screen.minY)
        box = rect.intersection(screen).offsetBy(dx:-screen.minX,dy:-screen.minY)
    }
}

/// Rotate around the tip rather than moving the tip away from its target.
public struct PointerArrow: Sendable {
    public let angle: CGFloat
    public let frame: CGRect

    public init(tip: CGPoint, screen: CGRect) {
        let left = screen.maxX - tip.x < 33
        let up = tip.y - screen.minY < 33
        angle = left ? (up ? .pi : -.pi/2) : (up ? .pi/2 : 0)
        frame = CGRect(x:tip.x - (left ? 32 : 2), y:tip.y - (up ? 2 : 32), width:34,height:34)
    }
}
