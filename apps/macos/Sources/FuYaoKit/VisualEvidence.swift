import Foundation

struct CaptureCandidate: Equatable, Sendable {
    let pid: pid_t
    let frame: CGRect
    let title: String
    let layer: Int

    /// A missing title conveys no information. It cannot be used to
    /// disambiguate two otherwise compatible windows in one process.
    static func match(_ candidates: [Self], pid: pid_t, frame: CGRect, title: String) -> Int? {
        guard pid > 0, frame.isUsable else { return nil }
        var found: Int?
        for (i, c) in candidates.enumerated() {
            let r = c.frame
            guard c.pid == pid, c.layer == 0, r.isUsable,
                  abs(r.minX - frame.minX) <= 2, abs(r.minY - frame.minY) <= 2,
                  abs(r.width - frame.width) <= 2, abs(r.height - frame.height) <= 2,
                  title.isEmpty || c.title.isEmpty || c.title == title else { continue }
            guard found == nil else { return nil }
            found = i
        }
        return found
    }
}

/// A screenshot and its redaction scans have different frame numbers.
extension SceneSample {
    func sameContext(as other: SceneSample) -> Bool {
        valid && other.valid && instance == other.instance && focusEpoch == other.focusEpoch
            && windowId == other.windowId && maskRev == other.maskRev
    }
}

extension VisualLayout {
    init(tiles: VisualTiles, camera: SceneSample, masks: [CGRect]) {
        self.init(tiles: tiles, instance: camera.instance, focusEpoch: camera.focusEpoch,
                  windowId: camera.windowId, maskRev: camera.maskRev, masks: masks)
    }
}

/// Local association only. A second image can have the exact same clock
/// reading, and an enriched observation can predate the actual exposure.
struct VisualEvidence: Sendable {
    let token = UUID()
    let camera: SceneSample
    let window: UInt32
    let rect: CGRect
    let at: Double
    private(set) var observation: SceneSample?

    init?(camera: SceneSample, window: UInt32, rect: CGRect, at: Double) {
        guard camera.valid, window != 0, rect.isUsable, at.isFinite,
              at >= Double(camera.capturedAt) else { return nil }
        self.camera = camera
        self.window = window
        self.rect = rect
        self.at = at
    }

    func attach(_ sample: SceneSample) -> Self? {
        guard observation == nil, camera.sameContext(as: sample) else { return nil }
        var value = self
        value.observation = sample
        return value
    }

    func fresh(now: Double, allowed: Bool) -> Bool {
        allowed && now >= at && now - at < 2500
    }

    /// The last OCR read is a new scan of the same scene. Check its own
    /// exposure time again at the platform boundary, after UI and AX work.
    func recentForTap(_ sample: SceneSample, now: Double) -> Bool {
        camera.sameContext(as: sample) && now >= at && now - at <= 250
    }

    func accepts(_ sample: SceneSample, window: UInt32, rect: CGRect, now: Double, allowed: Bool) -> Bool {
        observation == sample && self.window == window && self.rect == rect && fresh(now: now, allowed: allowed)
    }

    func sameWindow(as other: Self) -> Bool {
        window == other.window && rect == other.rect && camera.sameContext(as: other.camera)
    }
}
