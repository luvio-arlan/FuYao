import Foundation

/// Receives only measurement intervals, limits and the latency budget. The
/// generator never sends this process the trajectory, future or scenario name.
private struct Input: Decodable {
    let id: Int
    let history: [[Double]]
    let speed, acceleration, error, early, late, width, height, grid: Double
}

private struct Report: Encodable {
    let id, n: Int
    let reason: String
    let point, bounds: [Double]
    let ns: UInt64
}

@main struct Estimates {
    enum Failure: Error { case malformed, lost, stale }

    static func main() throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let counts = [2, 4, 8, 16, 32]
        let stage = CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)
        while let line = readLine() {
            let input = try decoder.decode(Input.self, from: Data(line.utf8))
            guard input.history.count == 32, input.history.allSatisfy({ $0.count == 3 }) else { throw Failure.malformed }
            let frames: [MotionWindow.Frame] = input.history.map { f in
                let box = CGRect(x: f[1] - input.width / 2, y: f[2] - input.height / 2,
                                 width: input.width, height: input.height)
                return .init(key: 42, at: f[0], box: box)
            }
            guard let last = frames.last else { throw Failure.lost }
            let t = last.at + input.early
            var results = [Report]()
            for i in counts.indices {
                let n = counts[(i + input.id) % counts.count]
                let history = Array(frames.suffix(n))
                let start = DispatchTime.now().uptimeNanoseconds
                let estimate = MotionWindow.estimate(history, speed: input.speed,
                    acceleration: input.acceleration, error: input.error, clockError: 0,
                    early: input.early, late: input.late, margin: 0.5, grid: input.grid)
                let point = estimate.hint(for: 42, at: t, inside: stage)
                let ns = DispatchTime.now().uptimeNanoseconds - start
                if point != nil {
                    guard estimate.hint(for: 43, at: t, inside: stage) == nil,
                          estimate.hint(for: 42, at: t, inside: stage, interrupted: true) == nil,
                          estimate.hint(for: 42, at: t, inside: stage, covered: [stage]) == nil,
                          estimate.hint(for: 42, at: last.at + input.late + 0.001, inside: stage) == nil
                    else { throw Failure.stale }
                }
                results.append(Report(id: input.id, n: n, reason: estimate.hold?.rawValue ?? "ok",
                                      point: point.map { [$0.x, $0.y] } ?? [],
                                      bounds: estimate.bounds.map { [$0.minX, $0.maxX, $0.minY, $0.maxY] } ?? [], ns: ns))
            }
            print(String(decoding: try encoder.encode(results), as: UTF8.self))
        }
    }
}
