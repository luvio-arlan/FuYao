import AppKit
import CoreText

/// 在一扇窗口的画面上把「要点的那个东西」找准。
/// 大图上估位置，模型常常差出十几个点；在放大的局部里从几个编好号的候选中挑一个，就很少出错。
/// 候选全由本机找：控件树里的控件、认出来的字、还有只有图形的图标。
enum Eyes {
    struct Mark: Equatable, Sendable {
        enum Kind: Sendable { case control, word, icon }
        var kind: Kind, name: String, rect: CGRect
        var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    }

    // MARK: 候选

    static func marks(_ shot: Scan.Shot, _ words: [WindowWords.Word], _ frame: WindowCapture.Frame?, in area: CGRect) -> [Mark] {
        var out = [Mark]()
        let window = shot.frames.first ?? area
        for i in shot.elements.indices.dropFirst() {
            let e = shot.elements[i], r = shot.displayFrame(i)
            guard e.shown, e.press || e.edit, !e.secret, r.isUsable, area.contains(CGPoint(x: r.midX, y: r.midY)),
                  r.width * r.height < window.width * window.height * 0.12 else { continue }
            out.append(Mark(kind: .control, name: e.label, rect: r))
        }
        let held = out.map(\.rect)
        for w in words where area.contains(CGPoint(x: w.rect.midX, y: w.rect.midY)) {
            // 字在某个小控件里面，就由那个控件代表。
            if let i = held.firstIndex(where: { $0.insetBy(dx: -2, dy: -2).contains(w.rect) && $0.height < w.rect.height * 4 }) {
                if out[i].name.isEmpty { out[i].name = w.text }
                continue
            }
            out.append(Mark(kind: .word, name: w.text, rect: w.rect))
        }
        if let frame {
            let taken = out.map(\.rect) + frame.exclusions
            out += icons(frame.image, bounds: frame.bounds, area: area, avoiding: taken).map { Mark(kind: .icon, name: "", rect: $0) }
        }
        return out
    }

    /// 只有图形、没有字的小东西。找的是一小团笔画，不管它画的是什么，深色浅色界面都一样。
    static func icons(_ image: CGImage, bounds: CGRect, area: CGRect, avoiding: [CGRect]) -> [CGRect] {
        guard let crop = cut(image, bounds, area) else { return [] }
        let w = Int(area.width), h = Int(area.height)
        guard w > 12, h > 12, w * h < 3_000_000 else { return [] }
        var gray = [UInt8](repeating: 0, count: w * h)
        let ok = gray.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .medium
            c.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return [] }
        var on = [Bool](repeating: false, count: w * h)
        gray.withUnsafeBufferPointer { g in
            for y in 0..<(h - 1) {
                for x in 0..<(w - 1) {
                    let i = y * w + x, v = Int(g[i])
                    guard max(abs(Int(g[i + 1]) - v), abs(Int(g[i + w]) - v)) > 22 else { continue }
                    // 一个图标常由几笔组成，隔一两个点的算一团。
                    for dy in -1...2 { for dx in -1...2 where (0..<h).contains(y + dy) && (0..<w).contains(x + dx) { on[(y + dy) * w + x + dx] = true } }
                }
            }
        }
        var out = [CGRect](), stack = [Int]()
        for start in on.indices where on[start] {
            var (l, r, t, b, n) = (w, 0, h, 0, 0)
            stack.append(start)
            on[start] = false
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                (l, r, t, b, n) = (min(l, x), max(r, x), min(t, y), max(b, y), n + 1)
                if x > 0, on[i - 1] { on[i - 1] = false; stack.append(i - 1) }
                if x + 1 < w, on[i + 1] { on[i + 1] = false; stack.append(i + 1) }
                if y > 0, on[i - w] { on[i - w] = false; stack.append(i - w) }
                if y + 1 < h, on[i + w] { on[i + w] = false; stack.append(i + w) }
            }
            let box = CGRect(x: area.minX + CGFloat(l) + 1, y: area.minY + CGFloat(t) + 1, width: CGFloat(r - l) - 2, height: CGFloat(b - t) - 2)
            let long = max(box.width, box.height), thin = min(box.width, box.height)
            // 「···」这样又扁又细的也是按钮，更长的多半是分隔线。
            guard (8...68).contains(long), thin >= 2, thin >= 7 || long <= 22, long < thin * 7, n > 30 else { continue }
            guard !avoiding.contains(where: { let o = $0.intersection(box); return !o.isNull && o.width * o.height > box.width * box.height * 0.35 }) else { continue }
            out.append(box)
            if out.count == 160 { break }
        }
        return out
    }

    // MARK: 本机就能定的

    static func plain(_ s: String) -> String {
        var t = s.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
        for tail in ["按钮", "图标", "选项", "标签", "链接", "输入框", "button", "icon", "link", "tab"] where t.hasSuffix(tail) && t.count > tail.count { t.removeLast(tail.count) }
        return t
    }

    /// 要找的东西有名字，眼前又只有一处叫这个名字，就是它。名字相近的不算，留给模型看图。
    static func named(_ note: String, _ marks: [Mark], near p: CGPoint, reach: CGFloat) -> Mark? {
        let want = plain(note)
        guard !want.isEmpty else { return nil }
        let same = marks.filter { plain($0.name) == want }
        guard same.count == 1, let m = same.first, hypot(m.center.x - p.x, m.center.y - p.y) <= reach else { return nil }
        return m
    }

    /// 离得最近、够得着的那个候选。点落在框里的优先，框越小越优先。
    static func snap(_ p: CGPoint, _ marks: [Mark], slack: CGFloat = 9) -> Mark? {
        let inside = marks.filter { $0.rect.insetBy(dx: -2, dy: -2).contains(p) }
        if let m = inside.min(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) { return m }
        func far(_ r: CGRect) -> CGFloat { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
        let near = marks.map { ($0, far($0.rect)) }.filter { $0.1 <= slack }.sorted { $0.1 < $1.1 }
        // 两边差不多近，就是没定准，不替模型猜。
        if near.count > 1, near[1].1 - near[0].1 < 3 { return nil }
        return near.first?.0
    }

    // MARK: 放大

    /// 以 p 为中心取一块，挨着边就往里挪，不裁小。
    static func area(around p: CGPoint, share: CGFloat, in window: CGRect) -> CGRect {
        guard share < 1 else { return window }
        let w = min(window.width, max(window.width * share, 320)), h = min(window.height, max(window.height * share, 240))
        return CGRect(x: min(max(p.x - w / 2, window.minX), window.maxX - w), y: min(max(p.y - h / 2, window.minY), window.maxY - h), width: w, height: h).integral.intersection(window)
    }

    static func cut(_ image: CGImage, _ bounds: CGRect, _ area: CGRect) -> CGImage? {
        let sx = CGFloat(image.width) / bounds.width, sy = CGFloat(image.height) / bounds.height
        let r = CGRect(x: (area.minX - bounds.minX) * sx, y: (area.minY - bounds.minY) * sy, width: area.width * sx, height: area.height * sy).integral
        return image.cropping(to: r)
    }

    /// 放大的局部，候选各画一个细框，左上角写上编号。
    static func tagged(_ image: CGImage, bounds: CGRect, area: CGRect, marks: [Mark], side: CGFloat = 1180) -> CGImage? {
        guard let crop = cut(image, bounds, area) else { return nil }
        let k = min(3.2, side / max(area.width, area.height))
        let w = Int(area.width * k), h = Int(area.height * k)
        guard w > 8, h > 8, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ink = CGColor(red: 0.86, green: 0.05, blue: 0.42, alpha: 1), font = CTFontCreateWithName("Helvetica-Bold" as CFString, 15, nil)
        for (i, m) in marks.enumerated() {
            let r = CGRect(x: (m.rect.minX - area.minX) * k, y: CGFloat(h) - (m.rect.maxY - area.minY) * k, width: m.rect.width * k, height: m.rect.height * k).insetBy(dx: -3, dy: -3)
            c.setStrokeColor(ink)
            c.setLineWidth(1.6)
            c.stroke(r)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(i + 1), attributes: [
                .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]))
            let wide = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + 7
            let tag = CGRect(x: min(max(0, r.minX - 1), CGFloat(w) - wide), y: min(r.maxY, CGFloat(h) - 18), width: wide, height: 18)
            c.setFillColor(ink)
            c.fill(tag)
            c.textPosition = CGPoint(x: tag.minX + 3.5, y: tag.minY + 4)
            CTLineDraw(line, c)
        }
        return c.makeImage()
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.8) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    static func scaled(_ image: CGImage, side: CGFloat) -> CGImage {
        let k = side / CGFloat(max(image.width, image.height))
        guard k < 1, let c = CGContext(data: nil, width: Int(CGFloat(image.width) * k), height: Int(CGFloat(image.height) * k), bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return c.makeImage() ?? image
    }

    /// 两张同样大小的画面，哪一块变了。变得太多就是换了页，没有必要单独放大。
    static func changed(_ old: CGImage, _ new: CGImage, bounds: CGRect) -> CGRect? {
        guard old.width == new.width, old.height == new.height else { return nil }
        let a = Motion.grid(old), b = Motion.grid(new)
        guard let box = Motion.box(zip(a, b).map { Motion.differs($0, $1) }) else { return nil }
        guard box.width * box.height < 0.42 else { return nil }
        return CGRect(x: bounds.minX + box.minX * bounds.width, y: bounds.minY + box.minY * bounds.height, width: box.width * bounds.width, height: box.height * bounds.height)
    }
}

/// 模型看着放大图给的回答。
enum Glance: Equatable {
    case mark(Int), spot(CGPoint), absent

    static func read(_ text: String) -> Glance? {
        guard let a = text.lastIndex(of: "{"), let b = text[a...].firstIndex(of: "}"),
              let o = try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [String: Any] else { return nil }
        if let n = (o["n"] as? NSNumber)?.intValue { return n > 0 ? .mark(n) : .absent }
        if let x = (o["x"] as? NSNumber)?.doubleValue, let y = (o["y"] as? NSNumber)?.doubleValue, x >= 0, y >= 0 { return .spot(CGPoint(x: x, y: y)) }
        return nil
    }
}

/// 找准了的一处。
struct Aim {
    var point: CGPoint
    var mark: Eyes.Mark?
    /// 为此多问了模型几次。
    var asked = 0
}
