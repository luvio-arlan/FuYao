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

    /// Read one frame of context on the left. A worker boundary must not hide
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
                var sum = 0, squares = 0, detail = 0, color = 0, delta = 0, support = 0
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
                        support += min(18, distance)
                        delta += distance
                        j += 3
                        k += 3
                    }
                }
                let n = width * height
                let variance = squares * n - sum * sum
                return FrameOptics(luma: UInt8((sum + n / 2) / n),
                                   contrast: Int(Double(variance).squareRoot()) / n,
                                   detail: detail * 100 / (2 * n - width - height),
                                   color: color * 100 / n, delta: delta * 100 / stride,
                                   support: support * 100 / stride)
            }
        }
    }

    /// Only revisit the pixels at both ends of a short suspected insert.
    /// Treat A → B → A as one shot with an unusable interval, not as three
    /// distinct shots. No extrapolation across the start or end of the file.
    func transitions(_ values: [FrameOptics]) throws -> (cuts: [Int], blocked: [Int]) {
        guard values.count == count else { throw Issue.invalidRange }
        let stride = width * height * 3
        let maximum = max(1, fps * 150 / 1000)
        return try rgb.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var cuts = [Int]()
            // A longer pulse can enclose an earlier, shorter one. Store their
            // union before converting to the ordered list used by prefix sums.
            var blocked = Array(repeating: false, count: count)
            for i in FrameOptics.boundaries(values) {
                try Task.checkCancellation()
                if let start = cuts.last, i - start <= maximum {
                    let a = (start - 1) * stride, b = i * stride
                    let threshold = min(800, min(values[start].delta, values[i].delta) / 4)
                    var distance = 0
                    for index in 0..<stride {
                        distance += abs(Int(bytes[a + index]) - Int(bytes[b + index]))
                    }
                    if distance * 100 / stride <= threshold {
                        cuts.removeLast()
                        for j in start..<i { blocked[j] = true }
                        continue
                    }
                }
                cuts.append(i)
            }
            return (cuts, blocked.indices.filter { blocked[$0] })
        }
    }
}

struct FrameOptics: Equatable, Sendable {
    let luma: UInt8
    let contrast: Int
    /// Mean spatial gradient, channel range and registered RGB difference
    /// from the previous frame, in hundredths of an 8-bit level.
    let detail, color, delta: Int
    /// Spatial support for a weak change. Cap each pixel's contribution at
    /// six levels so that a small fast subject cannot dominate this measure.
    let support: Int

    /// Indices immediately AFTER candidate hard cuts. Never count
    /// frame zero as a neighbor, as its difference is zero by construction.
    static func boundaries(_ values: [Self]) -> [Int] {
        var cuts = [Int]()
        for i in values.indices.dropFirst() {
            let value = values[i]
            guard value.delta >= 550, value.delta >= 1800 || value.support >= 250 else { continue }
            var neighbors = [Int]()
            for j in max(1, i - 4)...min(values.count - 1, i + 4) where j != i {
                neighbors.append(values[j].delta)
            }
            neighbors.sort()
            let typical = neighbors.isEmpty ? 0 : neighbors[neighbors.count / 2]
            guard value.delta >= typical * 3 + 250 else { continue }
            cuts.append(i)
        }
        return cuts
    }
}
