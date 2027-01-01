import AppKit

/// 一个会看图的模型到底看得多准。不按名字猜，给它看一张本机画的「视力表」，量一次就知道。
/// 图里只有几个图标，没有用户的任何内容。
public struct Eyesight: Codable, Equatable, Sendable {
    public enum Level: Sendable { case sharp, fair, coarse }

    /// 中位误差，按 1280 宽的图算，单位是点。
    public var error: Double
    public var hits: Int
    public var of: Int
    /// 有的模型不按约定的 0–1000 回答，这里记下怎么换算成 0–1。
    var across = 0.001, down = 0.001, swapped = false

    public var level: Level {
        guard hits * 3 >= of * 2 else { return .coarse }
        return error <= 9 && hits >= of - 1 ? .sharp : error <= 26 ? .fair : .coarse
    }

    public var title: String {
        switch level {
        case .sharp: L("很准", "Sharp")
        case .fair: L("够用", "Good")
        case .coarse: L("偏差较大", "Rough")
        }
    }

    /// 点画面上没有名字的东西时怎么办。
    public var advice: String {
        switch level {
        case .sharp: L("实测过，小图标也能直接点中", "Measured. It can hit small icons directly")
        case .fair: L("实测过，点小图标前会先放大核对", "Measured. Small icons are checked up close first")
        case .coarse: L("实测过，每次都会放大、编上号再点", "Measured. Targets are enlarged and numbered every time")
        }
    }

    /// 每次放大取多大一块。看得越不准，给的余地越大。
    var share: CGFloat { switch level { case .sharp: 0.26; case .fair: 0.36; case .coarse: 0.55 } }

    func place(_ x: Double, _ y: Double) -> CGPoint {
        let (a, b) = swapped ? (y, x) : (x, y)
        return CGPoint(x: min(1, max(0, a * across)), y: min(1, max(0, b * down)))
    }

    static let size = CGSize(width: 1280, height: 800)
    private static let shapes = [("star", "star.fill"), ("heart", "heart.fill"), ("bell", "bell.fill"), ("gear", "gearshape.fill"), ("cloud", "cloud.fill"),
                                 ("lock", "lock.fill"), ("flag", "flag.fill"), ("camera", "camera.fill")]

    /// 每次摆放的位置不同，背不下来。
    @MainActor static func chart<G: RandomNumberGenerator>(_ g: inout G) -> (image: CGImage, truth: [String: CGPoint])? {
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 0.97, alpha: 1))
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(CGColor(gray: 0.91, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 210, height: size.height))
        let was = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        defer { NSGraphicsContext.current = was }
        var cells = (0..<24).map { $0 }
        cells.shuffle(using: &g)
        var truth = [String: CGPoint]()
        for (i, (name, symbol)) in shapes.enumerated() {
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 21, weight: .regular).applying(.init(paletteColors: [NSColor(white: 0.25, alpha: 1)]))) else { return nil }
            let cell = cells[i], w = size.width / 6, h = size.height / 4
            let x = (CGFloat(cell % 6) + .random(in: 0.2...0.8, using: &g)) * w, y = (CGFloat(cell / 6) + .random(in: 0.2...0.8, using: &g)) * h
            image.draw(in: CGRect(x: x - image.size.width / 2, y: y - image.size.height / 2, width: image.size.width, height: image.size.height))
            truth[name] = CGPoint(x: x / size.width, y: 1 - y / size.height)
        }
        for cell in cells.dropFirst(shapes.count) {
            let w = size.width / 6, h = size.height / 4
            NSAttributedString(string: ["Library", "Recent", "设置", "Downloads", "全部", "History"].randomElement(using: &g)!, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: 0.45, alpha: 1)])
                .draw(at: CGPoint(x: (CGFloat(cell % 6) + 0.3) * w, y: (CGFloat(cell / 6) + 0.45) * h))
        }
        return c.makeImage().map { ($0, truth) }
    }

    /// 哪种换算误差最小，它用的就是哪种。
    static func grade(_ text: String, truth: [String: CGPoint]) -> Eyesight? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [String: Any] else { return nil }
        let said = truth.keys.compactMap { k -> (CGPoint, Double, Double)? in
            guard let v = o[k] as? [NSNumber], v.count == 2, let t = truth[k] else { return nil }
            return (t, v[0].doubleValue, v[1].doubleValue)
        }
        guard said.count * 2 > truth.count else { return Eyesight(error: 999, hits: 0, of: truth.count) }
        var best: Eyesight?
        for (x, y) in [(0.001, 0.001), (1.0, 1.0), (1 / size.width, 1 / size.height), (0.01, 0.01), (1 / 999, 1 / 999)] {
            for swap in [false, true] {
                var e = Eyesight(error: 0, hits: 0, of: truth.count, across: x, down: y, swapped: swap)
                let off = said.map { t, a, b -> Double in
                    let p = e.place(a, b)
                    return hypot((p.x - t.x) * size.width, (p.y - t.y) * size.height)
                }.sorted()
                e.error = (off[off.count / 2] * 10).rounded() / 10
                e.hits = off.filter { $0 <= 22 }.count
                // 差不多时用约定的那种，免得碰巧。
                if best.map({ e.error < $0.error * 0.8 - 0.5 }) ?? true { best = e }
            }
        }
        return best
    }
}
