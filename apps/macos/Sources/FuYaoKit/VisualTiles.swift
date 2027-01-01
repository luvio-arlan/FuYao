import Foundation

/// Short-lived comparison of two *masked* images from this process.
/// A difference can veto a tap. Equal tiles never establish which object
/// is present, whether it can be clicked, or what a click will do.
struct VisualTiles: Sendable, Equatable {
    enum Change: Sendable { case unknown, stable, inside, changed }

    private static let step = 8
    private let bounds: CGRect
    private let width, height, channels: Int
    private let codes: [Int]

    init?(_ pixels: UnsafeRawBufferPointer, width: Int, height: Int, row: Int,
          channels: Int, bounds: CGRect) {
        guard bounds.isUsable, bounds.maxX.isFinite, bounds.maxY.isFinite,
              (2...4096).contains(width), (2...4096).contains(height),
              channels == 1 || channels == 4, row >= channels * width, row <= pixels.count / height
        else { return nil }
        self.bounds = bounds
        self.width = width
        self.height = height
        self.channels = channels
        let step = Self.step
        var hashes: [Int] = []
        hashes.reserveCapacity(((width+step-1)/step) * ((height+step-1)/step))
        for y in stride(from: 0, to: height, by: step) {
            if Task.isCancelled { return nil }
            for x in stride(from: 0, to: width, by: step) {
                var hash = Hasher()
                let count = min(step, width-x) * channels
                for i in y..<min(y+step, height) {
                    let start = i * row + x * channels
                    hash.combine(bytes: UnsafeRawBufferPointer(rebasing: pixels[start..<start+count]))
                }
                hashes.append(hash.finalize())
            }
        }
        codes = hashes
    }

    /// Compare at the *original* location. Ignore the rest of the screen.
    /// A change confined to the old label's footprint plus the OCR drift
    /// allowance is distinguished from a change in the enclosing record.
    func check(_ newer: Self, around target: CGRect) -> Change {
        guard bounds == newer.bounds, width == newer.width, height == newer.height,
              channels == newer.channels,
              let area = VisualRegion(window: bounds, pixels: .init(width: width, height: height),
                                      target: target) else { return .unknown }
        let inner = target.insetBy(dx: -3, dy: -3)
        let sx = CGFloat(width)/bounds.width, sy = CGFloat(height)/bounds.height
        let startX = (inner.minX-bounds.minX) * sx, endX = (inner.maxX-bounds.minX) * sx
        let startY = (inner.minY-bounds.minY) * sy, endY = (inner.maxY-bounds.minY) * sy
        let step = Self.step, columns = (width+step-1)/step
        var hasSurroundings = false, inside = false
        for y in Int(area.crop.minY)/step...(Int(area.crop.maxY)-1)/step {
            let touchesY = CGFloat(y*step) < endY && CGFloat((y+1)*step) > startY
            for x in Int(area.crop.minX)/step...(Int(area.crop.maxX)-1)/step {
                let i = y * columns + x
                if touchesY && CGFloat(x*step) < endX && CGFloat((x+1)*step) > startX {
                    if codes[i] != newer.codes[i] { inside = true }
                } else {
                    hasSurroundings = true
                    guard codes[i] == newer.codes[i] else { return .changed }
                }
            }
        }
        guard hasSurroundings else { return .unknown }
        return inside ? .inside : .stable
    }
}
