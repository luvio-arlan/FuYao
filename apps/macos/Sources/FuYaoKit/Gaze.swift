import AppKit
import CoreMedia
import os
import ScreenCaptureKit
import VideoToolbox

/// 画面在哪里动、哪里一直在动。把窗口分成小格，只记每格的平均颜色。
struct Motion: Sendable {
    static let columns = 48, rows = 30
    typealias Cell = SIMD3<Float>

    struct Mark: Sendable { let grid: [Cell], restless: [Bool], at: Double }

    private(set) var grid: [Cell] = []
    private(set) var stillSince = 0.0
    private var last: [Double], runs: [Int], since: [Double]

    init() {
        let n = Self.columns * Self.rows
        (last, runs, since) = (.init(repeating: -1e9, count: n), .init(repeating: 0, count: n), .init(repeating: -1e9, count: n))
    }

    static func differs(_ a: Cell, _ b: Cell) -> Bool { let d = a - b; return max(abs(d.x), abs(d.y), abs(d.z)) > 3.2 }

    /// 时间都按毫秒。歌词、进度条、转圈这些自己会动的地方：两秒里动了三次以上。
    func restless(at now: Double) -> [Bool] { runs.indices.map { runs[$0] >= 3 && now - last[$0] < 2000 } }

    /// 返回除了本来就在动的地方以外，有没有新的变化。
    @discardableResult
    mutating func push(_ g: [Cell], at now: Double) -> Bool {
        guard g.count == last.count else { return false }
        guard !grid.isEmpty else { (grid, stillSince) = (g, now); return false }
        let busy = restless(at: now)
        var fresh = false
        for i in g.indices where Self.differs(grid[i], g[i]) {
            if now - since[i] > 2000 { (since[i], runs[i]) = (now, 0) }
            runs[i] += 1
            last[i] = now
            if !busy[i] { fresh = true }
        }
        grid = g
        if fresh { stillSince = now }
        return fresh
    }

    func mark(at now: Double) -> Mark { Mark(grid: grid, restless: restless(at: now), at: now) }

    /// 动手以后变了的地方（0–1）。`outside` 里的不算：鼠标一到，按钮自己常会变个颜色。
    func effect(since m: Mark, outside: CGRect? = nil) -> CGRect? {
        guard m.grid.count == grid.count else { return nil }
        let quiet = outside.map { r in r.insetBy(dx: -1.0 / CGFloat(Self.columns), dy: -1.0 / CGFloat(Self.rows)) }
        return Self.box(grid.indices.map { i in
            guard !m.restless[i], Self.differs(m.grid[i], grid[i]) else { return false }
            let c = CGPoint(x: (CGFloat(i % Self.columns) + 0.5) / CGFloat(Self.columns), y: (CGFloat(i / Self.columns) + 0.5) / CGFloat(Self.rows))
            return quiet?.contains(c) != true
        })
    }

    static func box(_ on: [Bool]) -> CGRect? {
        var (l, r, t, b) = (columns, -1, rows, -1)
        for i in on.indices where on[i] { (l, r, t, b) = (min(l, i % columns), max(r, i % columns), min(t, i / columns), max(b, i / columns)) }
        guard r >= 0 else { return nil }
        return CGRect(x: CGFloat(l) / CGFloat(columns), y: CGFloat(t) / CGFloat(rows), width: CGFloat(r - l + 1) / CGFloat(columns), height: CGFloat(b - t + 1) / CGFloat(rows))
    }

    static func grid(_ image: CGImage) -> [Cell] {
        let w = columns * 8, h = rows * 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return px.withUnsafeBytes { grid($0.baseAddress!, width: w, height: h, row: w * 4, step: 1) }
    }

    static func grid(_ p: UnsafeRawPointer, width: Int, height: Int, row: Int, step: Int) -> [Cell] {
        var sum = [Cell](repeating: .zero, count: columns * rows), n = [Float](repeating: 0, count: columns * rows)
        for y in stride(from: 0, to: height, by: step) {
            let line = p + y * row, cy = y * rows / height * columns
            for x in stride(from: 0, to: width, by: step) {
                let q = (line + x * 4).assumingMemoryBound(to: UInt8.self), i = cy + x * columns / width
                sum[i] += Cell(Float(q[0]), Float(q[1]), Float(q[2]))
                n[i] += 1
            }
        }
        for i in sum.indices where n[i] > 0 { sum[i] /= n[i] }
        return sum
    }
}

/// 动手的时候一直看着那扇窗口，不是隔一会儿拍一张。
/// 知道它什么时候安定下来、点完以后哪里变了、两次动作之间有什么一闪而过。画面只在本机看，不保存。
/// 以后接实时看视频的模型，也从这里取画面。
@MainActor
final class Gaze {
    private var feed = Feed()
    private var stream: SCStream?
    private var target: (window: Actuator.Window, bounds: CGRect)?
    private var opening: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var marks: [String: Motion.Mark] = [:]

    var watching: Bool { stream != nil && feed.fed }

    func watch(_ window: Actuator.Window) {
        closing?.cancel()
        guard WindowCapture.allowed, let bounds = AX.frame(window.window), bounds.isUsable else { return close() }
        if let target, target.window.identity == window.identity, CFEqual(target.window.window, window.window),
           target.bounds == bounds, stream != nil || opening != nil { return }
        close()
        target = (window, bounds)
        // Each stream owns a different sink. A final callback or stop error from a
        // retired SCStream cannot supply pixels or reset the new window's motion.
        feed = Feed()
        opening = Task { [weak self, feed] in
            defer { if self?.feed === feed { self?.opening = nil } }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true), !Task.isCancelled else { return }
            let all = content.windows
            let list = all.map { WindowCapture.Candidate(pid: $0.owningApplication?.processID ?? -1, frame: $0.frame, title: $0.title ?? "", layer: $0.windowLayer) }
            guard let i = WindowCapture.match(list, pid: window.pid, frame: bounds, title: window.title),
                  window.current(), AX.frame(window.window) == bounds else { return }
            let c = SCStreamConfiguration(), k = min(1, 1440 / max(bounds.width, bounds.height))
            (c.width, c.height) = (max(1, Int(bounds.width * k)), max(1, Int(bounds.height * k)))
            c.minimumFrameInterval = CMTime(value: 1, timescale: 12)
            c.pixelFormat = kCVPixelFormatType_32BGRA
            (c.showsCursor, c.capturesAudio, c.ignoreShadowsSingleWindow) = (false, false, true)
            let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: all[i]), configuration: c, delegate: feed)
            feed.reset()
            guard (try? s.addStreamOutput(feed, type: .screen, sampleHandlerQueue: feed.queue)) != nil, (try? await s.startCapture()) != nil else { return }
            guard !Task.isCancelled, let self, self.feed === feed, window.current(),
                  AX.frame(window.window) == bounds else { return s.stopCapture { _ in } }
            self.stream = s
        }
    }

    /// 事情做完再留一会儿，接着说下一句时不用重开。
    func linger() {
        closing?.cancel()
        guard stream != nil || opening != nil else { return }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() {
        opening?.cancel()
        opening = nil
        stream?.stopCapture { _ in }
        stream = nil
        target = nil
        marks = [:]
        feed.reset()
    }

    /// 等画面安定。自己一直在动的地方不算，所以放着歌也等得到。
    func settle(_ still: Double = 160, atMost: Double = 1500) async {
        guard watching else { return }
        let begun = Ledger.now
        while !Task.isCancelled, Ledger.now - begun < atMost, feed.still() < still { try? await Task.sleep(for: .milliseconds(30)) }
    }

    func mark(_ id: String, in window: Actuator.Window) {
        guard watching, let target, target.window.identity == window.identity,
              CFEqual(target.window.window, window.window), target.bounds == AX.frame(window.window) else { return }
        marks[id] = feed.mark()
    }
    func drop(_ id: String) { marks[id] = nil }

    /// 这一下以后变了的地方。没有在看就返回 nil，由别的办法去核对。
    func effect(_ id: String, aimed: CGRect?) -> CGRect? {
        guard watching, let m = marks[id], let target, target.window.current(),
              target.bounds == AX.frame(target.window.window) else { return nil }
        let b = target.bounds
        let inside = aimed.map { CGRect(x: ($0.minX - b.minX) / b.width, y: ($0.minY - b.minY) / b.height, width: $0.width / b.width, height: $0.height / b.height) }
        return feed.effect(m, inside)
    }

    /// 出现过又消失了的画面，比如一闪而过的提示。取走就没有了。
    func flashes(in shot: Scan.Shot) -> [WindowCapture.Frame] {
        let images = feed.takeKeys()
        guard !images.isEmpty, !shot.partial, WindowCapture.allowed, let target,
              target.window.matches(shot), target.window.current(),
              target.bounds == shot.frames.first, target.bounds == AX.frame(target.window.window) else { return [] }
        return images.map { WindowCapture.Frame(image: $0, bounds: target.bounds, id: 0) }
    }

    private final class Feed: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "app.fuyao.gaze", qos: .userInitiated)
        private struct State {
            var motion = Motion()
            var held: CVPixelBuffer?
            var keys: [CGImage] = []
            var fed = false
        }
        private let state = OSAllocatedUnfairLock(uncheckedState: State())

        var fed: Bool { state.withLockUnchecked { $0.fed } }
        func reset() { state.withLockUnchecked { $0 = State() } }
        func still() -> Double { state.withLockUnchecked { Ledger.now - $0.motion.stillSince } }
        func mark() -> Motion.Mark { state.withLockUnchecked { $0.motion.mark(at: Ledger.now) } }
        func effect(_ m: Motion.Mark, _ r: CGRect?) -> CGRect? { state.withLockUnchecked { $0.motion.effect(since: m, outside: r) } }
        func takeKeys() -> [CGImage] { state.withLockUnchecked { s in defer { s.keys = [] }; return s.keys } }

        func stream(_: SCStream, didStopWithError _: any Error) { reset() }

        func stream(_: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, let px = b.imageBuffer else { return }
            CVPixelBufferLockBaseAddress(px, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
            guard let p = CVPixelBufferGetBaseAddress(px) else { return }
            let g = Motion.grid(p, width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px), row: CVPixelBufferGetBytesPerRow(px), step: 3)
            let now = Ledger.now
            let leaving: CVPixelBuffer? = state.withLockUnchecked { s in
                let calm = now - s.motion.stillSince
                let fresh = s.motion.push(g, at: now)
                defer { s.held = px; s.fed = true }
                // 安定了一小会儿的画面正要变掉：把它留下来。
                return fresh && calm > 150 && calm < 5000 && s.keys.count < 4 ? s.held : nil
            }
            if let leaving {
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(leaving, options: nil, imageOut: &image)
                if let image { state.withLockUnchecked { $0.keys.append(image) } }
            }
        }
    }
}
