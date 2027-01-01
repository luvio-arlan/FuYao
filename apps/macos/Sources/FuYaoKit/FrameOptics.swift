import Foundation

/// A decoded, fixed-rate, RGB24 proxy. Each import has its own identity even
/// when the frame count, dimensions and file name have not changed.
struct ShotFilm: Sendable {
    enum Issue: Error { case malformed, invalidRange }

    let id = UUID()
    let width, height, fps, count: Int
    private let rgb: Data

    init(rgb: Data, width: Int, height: Int, fps: Int) throws {
        guard (16...320).contains(width), (16...320).contains(height), (1...120).contains(fps),
              !rgb.isEmpty, rgb.count <= 256 * 1024 * 1024 else { throw Issue.malformed }
        let stride = width * height * 3
        guard rgb.count.isMultiple(of: stride), rgb.count / stride <= 16_384 else { throw Issue.malformed }
        self.rgb = rgb
        self.width = width
        self.height = height
        self.fps = fps
        count = rgb.count / stride
    }

    /// Read up to two frames of context on the left. A worker boundary must not hide
    /// a cut, nor generate a second receipt for that frame.
    func measure(_ range: Range<Int>) throws -> [FrameOptics] {
        guard range.lowerBound >= 0, range.upperBound <= count, !range.isEmpty else { throw Issue.invalidRange }
        let stride = width * height * 3
        return try rgb.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var row = Array(repeating: 0, count: width)
            return try range.map { i in
                try Task.checkCancellation()
                let offset = i * stride
                let previous = max(0, i - 1) * stride
                var sum = 0, squares = 0, detail = 0, color = 0, delta = 0, changed = 0
                var j = offset
                var k = previous
                for y in 0..<height {
                    var left = 0
                    for x in 0..<width {
                        let r = Int(bytes[j]), g = Int(bytes[j + 1]), b = Int(bytes[j + 2])
                        let luma = (54 * r + 183 * g + 19 * b + 128) >> 8
                        sum += luma
                        squares += luma * luma
                        color += max(r,g,b) - min(r,g,b)
                        if x > 0 { detail += abs(luma - left) }
                        if y > 0 { detail += abs(luma - row[x]) }
                        row[x] = luma
                        left = luma
                        let distance = abs(r - Int(bytes[k])) + abs(g - Int(bytes[k + 1])) + abs(b - Int(bytes[k + 2]))
                        if distance >= 18 { changed += 1 }
                        delta += distance
                        j += 3
                        k += 3
                    }
                }
                let n = width * height
                let variance = squares * n - sum * sum
                let change = delta * 100 / stride
                var bridge: Int?
                if i >= 2, change >= FrameOptics.minimum {
                    var skip = 0
                    for index in offset..<(offset + stride) {
                        skip += abs(Int(bytes[index]) - Int(bytes[index - stride * 2]))
                    }
                    bridge = skip * 100 / stride
                }
                return FrameOptics(luma: UInt8((sum + n / 2) / n),
                                   contrast: Int(Double(variance).squareRoot()) / n,
                                   detail: detail * 100 / (2 * n - width - height),
                                   color: color * 100 / n, delta: change,
                                   spread: changed * 100 / n, bridge: bridge)
            }
        }
    }
}

struct FrameOptics: Equatable, Sendable {
    let luma: UInt8
    let contrast: Int
    /// Mean spatial gradient, channel range and registered RGB difference
    /// from the previous frame, in hundredths of an 8-bit level.
    let detail, color, delta: Int
    let spread: Int
    /// Difference to frame i-2. Only needed after a large change.
    let bridge: Int?
    fileprivate static let minimum = 550

    /// Indices immediately AFTER hard cuts and unusable one-frame pulses. Never count
    /// frame zero as a neighbor, as its difference is zero by construction.
    static func transitions(_ values: [Self]) -> (cuts: [Int], blocked: [Int]) {
        var cuts = [Int]()
        var blocked = [Int]()
        for i in values.indices.dropFirst() {
            let value = values[i]
            guard value.delta >= minimum, value.delta >= 1800 || value.spread >= 60 else { continue }
            var neighbors = [Int]()
            for j in max(1, i - 4)...min(values.count - 1, i + 4) where j != i {
                neighbors.append(values[j].delta)
            }
            neighbors.sort()
            let typical = neighbors.isEmpty ? 0 : neighbors[neighbors.count / 2]
            guard value.delta >= typical * 3 + 250 else { continue }
            if cuts.last == i - 1, let bridge = value.bridge,
               bridge <= min(800, min(value.delta, values[i - 1].delta) / 4) {
                // A → B → A can be a flash or a genuine one-frame insert.
                // Keep it out of the edit without inventing an extra scene.
                cuts.removeLast()
                blocked.append(i - 1)
            } else {
                cuts.append(i)
            }
        }
        return (cuts, blocked)
    }
}
