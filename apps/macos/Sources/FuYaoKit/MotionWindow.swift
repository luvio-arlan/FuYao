import CoreFFI
import Foundation

/// A visual estimate for the isolated motion exercise. No AX, input API,
/// action handles or authority to advance a real task.
struct MotionWindow: Sendable {
    struct Frame: Sendable {
        /// Changes when the object or its enclosing scene is replaced.
        var key: UInt64
        var at: TimeInterval
        var box: CGRect
        var visible = true
    }

    enum Hold: String, Sendable { case invalid, inconsistent, ambiguous, grid }
    let bounds: CGRect?
    let hold: Hold?
    private var key: UInt64 = 0
    private var valid: ClosedRange<TimeInterval>?
    private var occupied: CGRect?
    private var marker: CGPoint?

    private static func usable(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.size.width > 0 && rect.size.height > 0
            && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }

    /// Clock error is the maximum absolute offset between a history timestamp
    /// and the measurement. early and late already include future display jitter.
    static func estimate(_ frames: [Frame], speed: Double, acceleration: Double,
                         error: Double, clockError: Double, early: Double, late: Double,
                         margin: Double, grid: Double) -> Self {
        let invalid = Self(bounds: nil, hold: .invalid)
        guard (2...32).contains(frames.count), let last = frames.last, last.key != 0,
              (0...100_000).contains(speed), (0...1e7).contains(acceleration),
              error.isFinite, error >= 0, (0...0.1).contains(clockError),
              early >= 0, early <= late, late <= 0.25,
              margin.isFinite, margin >= 0, [0.25, 0.5, 1, 2].contains(grid),
              frames.allSatisfy({ $0.key == last.key && $0.visible && usable($0.box)
                  && $0.box.size == last.box.size }) else { return invalid }

        let radius = (error + (speed * clockError).nextUp
                      + (0.5 * acceleration * clockError * clockError).nextUp).nextUp
        let cap = clockError == 0 ? speed : (speed + acceleration * clockError).nextUp
        func axis(_ position: (CGRect) -> CGFloat) -> FuyaMotionRange {
            let samples = frames.map { frame in
                let p = Double(position(frame.box))
                return FuyaMotionSample(at: frame.at, low: (p - radius).nextDown, high: (p + radius).nextUp)
            }
            return samples.withUnsafeBufferPointer {
                fuya_motion_range($0.baseAddress, $0.count, cap, acceleration, early, late)
            }
        }
        let x = axis(\.midX), y = axis(\.midY)
        guard x.status == FUYA_OK, y.status == FUYA_OK else {
            if x.status == FUYA_ERR_INPUT || y.status == FUYA_ERR_INPUT { return invalid }
            return Self(bounds: nil, hold: .inconsistent)
        }
        guard x.low <= x.high, y.low <= y.high else { return invalid }
        let bounds = CGRect(x: x.low, y: y.low, width: x.high - x.low, height: y.high - y.low)
        let w = Double(last.box.width) / 2, h = Double(last.box.height) / 2
        let left = ((x.high - w).nextUp + margin).nextUp
        let right = ((x.low + w).nextDown - margin).nextDown
        let top = ((y.high - h).nextUp + margin).nextUp
        let bottom = ((y.low + h).nextDown - margin).nextDown
        guard left <= right, top <= bottom else { return Self(bounds: bounds, hold: .ambiguous) }
        func align(_ a: Double, _ b: Double) -> Double? {
            let candidate = ((a + (b - a) / 2) / grid).rounded() * grid
            return a <= candidate && candidate <= b ? candidate : nil
        }
        guard let px = align(left, right), let py = align(top, bottom) else {
            return Self(bounds: bounds, hold: .grid)
        }
        return Self(bounds: bounds, hold: nil, key: last.key, valid: (last.at + early)...(last.at + late),
                    occupied: bounds.insetBy(dx: -w, dy: -h), marker: CGPoint(x: px, y: py))
    }

    func hint(for key: UInt64, at instant: TimeInterval, inside area: CGRect,
              covered: [CGRect] = [], interrupted: Bool = false) -> CGPoint? {
        guard self.key == key, !interrupted, valid?.contains(instant) == true,
              let occupied, Self.usable(occupied), Self.usable(area), area.contains(occupied),
              covered.allSatisfy({ Self.usable($0) && !$0.intersects(occupied) }) else { return nil }
        return marker
    }
}
