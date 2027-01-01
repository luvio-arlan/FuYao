import AppKit
import CoreText
import Vision

/// A last resort for a canvas or a remote desktop without accessible controls.
/// Recognition stays on this Mac. Results are valid only for this exact window.
enum WindowWords {
    typealias Word = VisualWord

    static func screenRect(_ normalized: CGRect, in window: CGRect) -> CGRect {
        VisualRegion.project(normalized, in: window)
    }

    /// 同一处的同一个字，两次认出来偶尔差一两笔，不算变化。数字自己会跳，也不算。
    static func changed(from old: [Word], to new: [Word]) -> Bool {
        func lettered(_ w: Word) -> Bool { w.text.contains(where: \.isLetter) }
        func still(_ w: Word, in list: [Word]) -> Bool {
            list.contains { o in
                if o.text == w.text { return true }
                guard o.rect.intersects(w.rect), abs(o.text.count - w.text.count) <= 1, w.text.count >= 3 else { return false }
                let same = zip(o.text, w.text).filter { $0 == $1 }.count
                return Double(same) >= Double(max(o.text.count, w.text.count)) * 0.7
            }
        }
        let (was, now) = (old.filter(lettered), new.filter(lettered))
        let moved = was.filter { !still($0, in: now) }.count + now.filter { !still($0, in: was) }.count
        return moved >= max(2, min(was.count, now.count) / 12)
    }

    @MainActor
    static func read(_ anchor: Actuator.Window) async throws -> [Word] { try await sight(anchor).words }

    /// 字和画面来自同一次拍摄，位置才对得上。画面留原始清晰度，放大时用。
    @MainActor
    static func sight(_ anchor: Actuator.Window, numbered: Bool = false) async throws -> (words: [Word], frame: WindowCapture.Frame) {
        guard let frame = try await WindowCapture.read(anchor, maxSide: 2880) else {
            throw Brain.Refusal(text: L("请检查录屏权限，并让目标窗口完整显示。", "Check Screen Recording access and keep the window visible."))
        }
        let work = Task.detached(priority: .userInitiated) {
            var lines = try words(frame, excluding: frame.exclusions)
            if numbered, !lines.isEmpty {
                let proof = try layout(frame)
                for i in lines.indices { lines[i].layout = proof }
            }
            return lines
        }
        let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        guard frame.current(in: anchor) else { throw AX.Failure.changed }
        return (result, frame)
    }

    /// Ephemeral fingerprints of the entire masked window. A local
    /// neighborhood misses a changed project header outside the crop.
    private static func layout(_ frame: WindowCapture.Frame) throws -> VisualLayout {
        try Task.checkCancellation()
        let w = frame.image.width, h = frame.image.height
        guard let camera = frame.evidence?.camera, camera.valid,
              (2...2880).contains(w), (2...2880).contains(h),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw AX.Failure.changed }
        var bytes = [UInt8](repeating: 0, count: w*h*4)
        let field = bytes.withUnsafeMutableBytes { raw -> VisualTiles? in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w*4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            c.draw(frame.image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard !Task.isCancelled else { return nil }
            return VisualTiles(UnsafeRawBufferPointer(raw), width: w, height: h,
                               row: w*4, channels: 4, bounds: frame.bounds)
        }
        try Task.checkCancellation()
        guard let field else { throw AX.Failure.changed }
        return VisualLayout(tiles: field, camera: camera, masks: frame.exclusions)
    }

    private static func request() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // 看的是别人的应用，跟扶摇自己的界面语言无关。中文在前也认得英文，反过来一个中文字都认不出。
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.006
        return request
    }

    /// E10 keeps the scale and minimum physical character height fixed.
    /// Production sightings still use the entire masked window.
    static func words(_ frame: WindowCapture.Frame, excluding areas: [CGRect],
                      around target: CGRect? = nil) throws -> [Word] {
        try Task.checkCancellation()
        let request = request()
        let full = Eyes.scaled(frame.image, side: 1900)
        let image: CGImage, bounds: CGRect
        if let target {
            let pixels = CGSize(width: full.width, height: full.height)
            guard let area = VisualRegion(window: frame.bounds, pixels: pixels, target: target),
                  let local = full.cropping(to: area.crop), local.width == Int(area.crop.width),
                  local.height == Int(area.crop.height) else { throw AX.Failure.changed }
            request.minimumTextHeight = min(1, request.minimumTextHeight * Float(full.height)/Float(local.height))
            image = local
            bounds = area.bounds
        } else {
            image = full
            bounds = frame.bounds
        }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        let lines = (request.results ?? []).compactMap { result -> Word? in
            // 系统只给 0.3、0.5、1 三档，认对的中文也常是 0.5。点之前还会重读核对。
            guard let best = result.topCandidates(1).first, best.confidence >= 0.25 else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            // 最低一档里，短的多半是把图标看成了字；三个字母以上的才收，比如「Play all」。
            guard best.confidence >= 0.45 || text.filter(\.isLetter).count >= 3 else { return nil }
            let rect = screenRect(result.boundingBox, in: bounds)
            guard !text.isEmpty, text.count <= 64, !AX.sensitiveName(text), rect.isUsable,
                  rect.height >= 6, !areas.contains(where: { $0.intersects(rect) }) else { return nil }
            return Word(text: text, rect: rect, id: frame.id, confidence: best.confidence)
        }.sorted {
            let a = ($0.rect.minY / 8).rounded(), b = ($1.rect.minY / 8).rounded()
            return a == b ? $0.rect.minX < $1.rect.minX : a < b
        }
        // Vision can miss a short label in a small crop. Retry on the exact
        // same masked frame only for an empty result. Never replace a changed
        // label or copy in a match from a different part of the window.
        guard let target, lines.isEmpty, !areas.contains(where: { $0.intersects(target) }),
              bounds != frame.bounds else { return lines }
        return try words(frame, excluding: areas).filter { bounds.intersects($0.rect) }
    }
}

public enum Warmup {
    @MainActor private static var done = false

    /// 每次装上新版本，系统头一回认字要准备十几秒，之后只要一百多毫秒。趁启动后没事先备好，别让用户等。
    @MainActor
    public static func words() {
        guard !done, WindowCapture.allowed else { return }
        done = true
        Task.detached(priority: .utility) { WindowWords.rehearse() }
    }
}

extension WindowWords {
    fileprivate static func rehearse() {
        guard let c = CGContext(data: nil, width: 160, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 160, height: 48))
        c.textPosition = CGPoint(x: 20, y: 12)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "扶摇", attributes: [.font: NSFont.systemFont(ofSize: 28)])), c)
        guard let image = c.makeImage() else { return }
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request()])
    }
}
