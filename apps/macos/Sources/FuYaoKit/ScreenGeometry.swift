import Foundation

extension CGRect {
    var isUsable: Bool {
        !isNull && !isInfinite && !isEmpty && width.isFinite && height.isFinite &&
        origin.x.isFinite && origin.y.isFinite && width > 1 && height > 1
    }

    /// A fractional box can lose a bit when an intersection reconstructs
    /// its width. Compare the original edges directly without an epsilon.
    func encloses(_ box: CGRect) -> Bool {
        isUsable && box.isUsable && maxX.isFinite && maxY.isFinite &&
            minX <= box.minX && minY <= box.minY && maxX >= box.maxX && maxY >= box.maxY
    }
}

/// A crop of an already redacted image. Both rectangles have a top-left
/// origin. Convert Vision's bottom-left coordinates exactly once.
struct VisualRegion: Sendable {
    let crop: CGRect     // integral pixels in the image used for OCR
    let bounds: CGRect   // the actual crop in global screen points

    init?(window: CGRect, pixels: CGSize, target: CGRect) {
        guard window.encloses(target),
              [pixels.width, pixels.height].allSatisfy({ (2...65536).contains($0) && $0.rounded() == $0 })
        else { return nil }
        // Keep the rest of the line. A crop hugging "Save" can make
        // "Save and submit" look identical to the old button.
        let area = target.insetBy(dx: -max(80, 5 * target.height),
                                  dy: -max(28, 2 * target.height)).intersection(window)
        guard area.isUsable else { return nil }
        let sx = pixels.width / window.width, sy = pixels.height / window.height
        let x0 = max(0, floor((area.minX - window.minX) * sx))
        let y0 = max(0, floor((area.minY - window.minY) * sy))
        let x1 = min(pixels.width, ceil((area.maxX - window.minX) * sx))
        let y1 = min(pixels.height, ceil((area.maxY - window.minY) * sy))
        crop = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        let left = window.minX + x0 / sx, top = window.minY + y0 / sy
        let right = x1 == pixels.width ? window.maxX : window.minX + x1 / sx
        let bottom = y1 == pixels.height ? window.maxY : window.minY + y1 / sy
        bounds = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        guard crop.isUsable, bounds.encloses(target) else { return nil }
    }

    static func project(_ normalized: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + bounds.width * normalized.minX,
               y: bounds.minY + bounds.height * (1 - normalized.maxY),
               width: normalized.width * bounds.width, height: normalized.height * bounds.height)
    }
}
