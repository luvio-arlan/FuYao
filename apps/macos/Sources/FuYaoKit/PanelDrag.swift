import CoreGraphics

/// A press doesn't change the saved position. Once the pointer crosses the
/// drag threshold we remain in a drag, even if it moves back onto a button.
/// The anchor is the visible top-center, so changing captions or shadows
/// during a drag cannot move the grab point.
public struct PanelDrag: Sendable {
    public let start: CGPoint
    public let top: CGPoint
    public private(set) var moved = false

    public init(from start: CGPoint, top: CGPoint) {
        self.start = start
        self.top = top
    }

    public mutating func move(to point: CGPoint) -> CGPoint? {
        let dx = point.x - start.x, dy = point.y - start.y
        guard dx.isFinite, dy.isFinite, moved || dx * dx + dy * dy > 9 else { return nil }
        moved = true
        return CGPoint(x: top.x + dx, y: top.y + dy)
    }
}
