import Foundation

/// Measure displacement over a sliding interval, never pointer coordinates
/// or total path length. Combine events that land in the same 4 ms window.
public struct TakeoverMovement: Sendable {
    private struct Delta: Sendable {
        let start: Double
        var x, y: CGFloat
    }
    private var recent: [Delta] = []
    private var last = -Double.infinity
    public private(set) var onset: Double?

    public init() {}

    public mutating func move(dx: CGFloat, dy: CGFloat, time: Double) -> Bool {
        onset = nil
        guard dx.isFinite, dy.isFinite, time.isFinite else { return false }
        if time < last { recent.removeAll(keepingCapacity:true) }
        last = time
        recent.removeAll { time - $0.start > 0.32 }
        if let i = recent.indices.last, time - recent[i].start < 0.004 {
            recent[i].x += dx
            recent[i].y += dy
        } else {
            recent.append(.init(start:time,x:dx,y:dy))
        }
        var x: CGFloat = 0, y: CGFloat = 0
        for slice in recent.reversed() {
            x += slice.x
            y += slice.y
            if x*x + y*y >= 28*28 {
                onset = slice.start
                return true
            }
        }
        return false
    }
}
