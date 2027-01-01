import AppKit
import ScreenCaptureKit

/// Only capture the one window that was read through Accessibility. If two windows
/// of the same application look alike, an absent capture is safer than a guess.
enum WindowCapture {
    typealias Candidate = CaptureCandidate

    static func match(_ candidates: [Candidate], pid: pid_t, frame: CGRect, title: String) -> Int? {
        Candidate.match(candidates, pid: pid, frame: frame, title: title)
    }

    struct Frame: @unchecked Sendable {
        let image: CGImage, bounds: CGRect
        let id: CGWindowID
        var exclusions: [CGRect] = []
        var taken = Ledger.now
        var evidence: VisualEvidence?
        var owner: Actuator.Window?

        @MainActor
        func current(in anchor: Actuator.Window) -> Bool {
            guard let evidence, let owner, !Task.isCancelled, !DesktopSession.unavailable,
                  owner.app == anchor.app, CFEqual(owner.window, anchor.window), owner.identity == anchor.identity,
                  anchor.current(), AX.frame(anchor.window) == bounds, evidence.window == id,
                  evidence.rect == bounds, LiveScene.recheck(evidence.camera, pid: anchor.pid)
            else { return false }
            return evidence.fresh(now: Ledger.now, allowed: WindowCapture.allowed)
        }

        @MainActor
        func attached(to shot: Scan.Shot, in anchor: Actuator.Window) -> Self? {
            guard !shot.partial, let sample = shot.sample, shot.frames.first == bounds, anchor.matches(shot),
                  let linked = evidence?.attach(sample), current(in: anchor) else { return nil }
            var attached = self
            attached.evidence = linked
            return attached
        }

        @MainActor
        func matches(_ shot: Scan.Shot, in anchor: Actuator.Window) -> Bool {
            guard !shot.partial, let sample = shot.sample, shot.frames.first == bounds,
                  anchor.matches(shot), current(in: anchor)
            else { return false }
            return evidence?.accepts(sample, window: id, rect: bounds, now: Ledger.now, allowed: true) == true
        }
    }

    /// 系统允许截窗口。检查脚本每次都用新副本，一截屏系统就会再问用户一遍，所以平时让它关着。
    static var allowed: Bool {
        #if FUYAO_DEV
        if ProcessInfo.processInfo.environment["FUYAO_NO_CAPTURE"] == "1" { return false }
        #endif
        return CGPreflightScreenCaptureAccess()
    }

    @MainActor
    static func read(_ target: Actuator.Window, maxSide: CGFloat = 1440) async throws -> Frame? {
        try Task.checkCancellation()
        guard !DesktopSession.unavailable, allowed, target.current(), maxSide.isFinite, (1...8192).contains(maxSide),
              let bounds = AX.frame(target.window), bounds.isUsable,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              !Task.isCancelled, target.current() else { return nil }
        let windows = content.windows
        let candidates = windows.map { Candidate(pid: $0.owningApplication?.processID ?? -1, frame: $0.frame, title: $0.title ?? "", layer: $0.windowLayer) }
        guard let index = match(candidates, pid: target.pid, frame: bounds, title: target.title) else { return nil }
        let window = windows[index]
        let config = SCStreamConfiguration()
        let factor = min(2, maxSide / max(bounds.width, bounds.height))
        config.width = max(1, Int(bounds.width * factor))
        config.height = max(1, Int(bounds.height * factor))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        let filter = SCContentFilter(desktopIndependentWindow: window)

        // A conversation may be seconds old. Bracket the actual capture
        // with fresh AX scans. An incomplete or moving mask invalidates it.
        func protection() async throws -> (Protection, SceneSample) {
            let shot = await Scan.capture(target.pid)
            try Task.checkCancellation()
            guard !DesktopSession.unavailable, allowed, target.current(), target.matches(shot),
                  let sample = shot.sample, LiveScene.current(sample),
                  AX.frame(target.window) == bounds else { throw AX.Failure.changed }
            guard let p = Protection(shot, bounds) else {
                throw Brain.Refusal(text: L("没法确定密码框在哪里，这张图就没有用。", "Skipped this image because protected fields couldn’t be located reliably."))
            }
            return (p, sample)
        }

        let (before, camera) = try await protection()
        let taken = Ledger.now
        guard let evidence = VisualEvidence(camera: camera, window: window.windowID, rect: bounds, at: taken),
              let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        try Task.checkCancellation()
        let (after, end) = try await protection()
        guard after == before, camera.sameContext(as: end) else { throw AX.Failure.changed }
        let original = Frame(image: image, bounds: bounds, id: window.windowID,
                             taken: taken, evidence: evidence, owner: target)
        guard original.current(in: target) else { throw AX.Failure.changed }
        if before.areas.isEmpty { return original }
        let masked = await Task.detached(priority: .userInitiated) { () -> Frame? in
            guard let image = before.redacted(original.image) else { return nil }
            return Frame(image: image, bounds: original.bounds, id: original.id, exclusions: before.areas,
                         taken: original.taken, evidence: original.evidence, owner: original.owner)
        }.value
        try Task.checkCancellation()
        guard original.current(in: target) else { throw AX.Failure.changed }
        return masked
    }

    struct Protection: Equatable, Sendable {
        let pid: pid_t
        let key: String, title: String
        let bounds: CGRect
        let areas: [CGRect]

        init?(_ shot: Scan.Shot, _ bounds: CGRect) {
            guard bounds.isUsable, !shot.partial, shot.pid != 0, !shot.windowKey.isEmpty,
                  !shot.elements.isEmpty, shot.elements.count == shot.frames.count,
                  shot.frames.first == bounds else { return nil }
            var areas = [CGRect]()
            for i in shot.elements.indices where shot.elements[i].secret {
                let rect = shot.frames[i]
                guard rect.isUsable else { return nil }
                if rect.intersects(bounds) { areas.append(rect.intersection(bounds)) }
            }
            pid = shot.pid
            key = shot.windowKey
            title = shot.window
            self.bounds = bounds
            self.areas = areas
        }

        // AX positions are points measured down from the top. Quartz draws
        // in pixels measured up from the bottom, including on other displays.
        func redacted(_ image: CGImage) -> CGImage? {
            if areas.isEmpty { return image }
            let width = image.width, height = image.height
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let sx = CGFloat(width) / bounds.width, sy = CGFloat(height) / bounds.height
            context.setFillColor(CGColor(gray: 0.18, alpha: 1))
            for r in areas {
                let rect = CGRect(x: (r.minX - bounds.minX) * sx, y: (bounds.maxY - r.maxY) * sy,
                                  width: r.width * sx, height: r.height * sy)
                context.fill(rect.insetBy(dx: -8, dy: -8).integral)
            }
            return context.makeImage()
        }
    }

    nonisolated static func jpeg(_ frame: Frame) -> Data? {
        NSBitmapImageRep(cgImage: frame.image).representation(using: .jpeg, properties: [.compressionFactor: 0.74])
    }
}
