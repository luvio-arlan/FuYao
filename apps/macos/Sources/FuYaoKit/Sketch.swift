import CoreGraphics
import Foundation

/// 屏幕上的一幅画里的一样东西。单位是画布：横 1600、纵 1000，左上角为原点，
/// 等比放进屏幕，圆不会变成椭圆。这里只有数据，怎么画出来是界面的事。
public struct Sketch: Identifiable, Equatable, Sendable {
    public enum Shape: String, Sendable, CaseIterable { case heart, star, circle, box, arrow, line, check, cross, text, path }

    public let id: UUID
    public internal(set) var name: String
    public internal(set) var shape: Shape
    /// 颜色名或 `#rrggbb`。认不出的颜色由界面换成默认色。
    public internal(set) var color: String
    public internal(set) var text: String
    /// 每一笔的中心线，按落笔的先后排列。
    public internal(set) var strokes: [[CGPoint]]
    public internal(set) var center: CGPoint
    /// 字号，只对文字有意义。
    public internal(set) var size: CGFloat

    public var bounds: CGRect {
        if shape == .text {
            // 中文约一字一宽，拉丁字母约半宽；只用来找空位，不用来排版。
            let wide = text.reduce(0.0) { $0 + ($1.isASCII ? 0.56 : 1.0) }
            let line = min(wide, 24), rows = max(1, (wide / 24).rounded(.up))
            return CGRect(x: center.x - (line + 1.6) * size / 2, y: center.y - (rows * 1.4 + 0.7) * size / 2,
                          width: (line + 1.6) * size, height: (rows * 1.4 + 0.7) * size)
        }
        return Self.box(strokes)
    }

    static func box(_ strokes: [[CGPoint]]) -> CGRect {
        let all = strokes.joined()
        guard let first = all.first else { return .null }
        return all.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    mutating func place(at p: CGPoint) {
        let move = CGVector(dx: p.x - center.x, dy: p.y - center.y)
        strokes = strokes.map { $0.map { CGPoint(x: $0.x + move.dx, y: $0.y + move.dy) } }
        center = p
    }

    mutating func grow(_ k: CGFloat) {
        let c = center
        strokes = strokes.map { $0.map { CGPoint(x: c.x + ($0.x - c.x) * k, y: c.y + ($0.y - c.y) * k) } }
        size = min(200, max(18, size * k))
    }

    /// 常见图形的笔顺。高度为 `size`，以原点为中心，和手画的顺序一样。
    static func outline(_ shape: Shape, size: CGFloat) -> [[CGPoint]] {
        func sweep(_ n: Int, _ f: (CGFloat) -> CGPoint) -> [CGPoint] { (0...n).map { f(CGFloat($0) / CGFloat(n)) } }
        func edge(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] { sweep(14) { CGPoint(x: a.x + (b.x - a.x) * $0, y: a.y + (b.y - a.y) * $0) } }
        let h = size / 2
        switch shape {
        case .heart:
            // 从凹口落笔，绕一圈回来，收笔略微越过起点。
            return [sweep(96) { t in
                let a = t * 2 * .pi * 1.008
                let x = 16 * pow(sin(a), 3), y = 13 * cos(a) - 5 * cos(2 * a) - 2 * cos(3 * a) - cos(4 * a)
                return CGPoint(x: x * size / 29, y: -(y + 2.5) * size / 29)
            }]
        case .star:
            let tips = (0..<6).map { i -> CGPoint in
                let a = CGFloat(i * 2 % 5) * 2 * .pi / 5 - .pi / 2
                return CGPoint(x: cos(a) * h * 1.05, y: sin(a) * h * 1.05)
            }
            // 一笔连成的五角星。
            return [zip(tips, tips.dropFirst()).flatMap { edge($0, $1) }]
        case .circle:
            return [sweep(80) { t in
                let a = -CGFloat.pi * 0.62 + t * 2 * .pi * 1.03, r = h * (1 + 0.018 * (t - 0.5))
                return CGPoint(x: cos(a) * r, y: sin(a) * r)
            }]
        case .box: return [rounded(CGRect(x: -h * 1.6, y: -h, width: h * 3.2, height: size))]
        case .check: return [edge(CGPoint(x: -h, y: h * 0.06), CGPoint(x: -h * 0.24, y: h * 0.78)) + edge(CGPoint(x: -h * 0.24, y: h * 0.78), CGPoint(x: h * 1.12, y: -h * 0.86))]
        case .cross: return [edge(CGPoint(x: -h * 0.86, y: -h * 0.86), CGPoint(x: h * 0.86, y: h * 0.86)), edge(CGPoint(x: h * 0.86, y: -h * 0.86), CGPoint(x: -h * 0.86, y: h * 0.86))]
        case .arrow: return arrow(CGPoint(x: -h * 1.5, y: h * 0.5), CGPoint(x: h * 1.5, y: -h * 0.5))
        case .line: return [edge(CGPoint(x: -h * 1.5, y: 0), CGPoint(x: h * 1.5, y: 0))]
        case .text, .path: return []
        }
    }

    static func rounded(_ r: CGRect) -> [CGPoint] {
        let k = min(26, r.width / 4, r.height / 4)
        var out: [CGPoint] = []
        let corners = [(r.maxX - k, r.minY + k, -CGFloat.pi / 2), (r.maxX - k, r.maxY - k, 0), (r.minX + k, r.maxY - k, .pi / 2), (r.minX + k, r.minY + k, .pi)]
        out.append(CGPoint(x: r.midX - r.width * 0.3, y: r.minY))
        for (x, y, from) in corners {
            for i in 0...8 {
                let a = from + CGFloat(i) / 8 * .pi / 2
                out.append(CGPoint(x: x + cos(a) * k, y: y + sin(a) * k))
            }
        }
        out.append(CGPoint(x: r.midX - r.width * 0.26, y: r.minY))
        return resample(out)
    }

    /// 带一点弧度的箭身，再补两笔箭头。
    static func arrow(_ a: CGPoint, _ b: CGPoint) -> [[CGPoint]] {
        let d = CGVector(dx: b.x - a.x, dy: b.y - a.y), len = max(1, hypot(d.dx, d.dy))
        let bend = min(46, len * 0.13)
        let c = CGPoint(x: (a.x + b.x) / 2 - d.dy / len * bend, y: (a.y + b.y) / 2 + d.dx / len * bend)
        let body = (0...36).map { i -> CGPoint in
            let t = CGFloat(i) / 36, u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
        let angle = atan2(b.y - c.y, b.x - c.x), head = min(54, max(20, len * 0.2))
        let wings = [CGFloat(-0.56), 0.56].map { CGPoint(x: b.x - cos(angle + $0) * head, y: b.y - sin(angle + $0) * head) }
        return [body, [wings[0], b, wings[1]]]
    }

    /// 点与点之间补密，笔尖才走得匀。
    static func resample(_ points: [CGPoint], step: CGFloat = 12) -> [CGPoint] {
        guard var last = points.first else { return [] }
        var out = [last]
        for p in points.dropFirst() {
            let d = hypot(p.x - last.x, p.y - last.y)
            if d > step {
                let n = min(200, Int(d / step))
                for i in 1...max(1, n) { let t = CGFloat(i) / CGFloat(n + 1); out.append(CGPoint(x: last.x + (p.x - last.x) * t, y: last.y + (p.y - last.y) * t)) }
            }
            out.append(p)
            last = p
        }
        return out
    }
}

/// 画在屏幕上的全部东西。停下、换话题都留着，直到用户擦掉或开始新任务。
@MainActor
public final class Sketchpad {
    public enum Change: Equatable, Sendable {
        /// `redraw` 为假时是改已有的一样：颜色、大小、位置平滑过渡，不重新落笔。
        case draw(Sketch, redraw: Bool)
        case remove([UUID])
    }

    public private(set) var items: [Sketch] = []
    /// 交给界面。返回假表示没有画到屏幕上。
    public var onChange: (Change) -> Bool = { _ in false }
    public nonisolated static let canvas = CGSize(width: 1600, height: 1000)
    static let limit = 60

    public var isEmpty: Bool { items.isEmpty }

    /// 告诉模型屏幕上现在有什么，只讲名字和位置。
    var described: [String] {
        items.suffix(16).map { s in
            let b = s.bounds, what = s.shape == .text ? "文字「\(s.text.prefix(40))」" : s.shape.rawValue
            return "\(s.name)（\(what)，\(s.color)，中心 \(Int(s.center.x)),\(Int(s.center.y))，高 \(Int(s.shape == .text ? s.size : b.height))）"
        }
    }

    private static let names: [Sketch.Shape: String] = [
        .heart: "爱心", .star: "星星", .circle: "圆圈", .box: "方框", .arrow: "箭头", .line: "直线", .check: "对勾", .cross: "叉", .text: "文字", .path: "画",
    ]
    private static func label(_ s: Sketch.Shape) -> String { AppLanguage.usesEnglish ? s.rawValue : names[s] ?? "画" }
    private static let colors: [Sketch.Shape: String] = [
        .heart: "red", .star: "yellow", .circle: "blue", .box: "blue", .arrow: "blue", .line: "blue", .check: "green", .cross: "red", .text: "ink", .path: "blue",
    ]

    /// 本机听懂的一笔。放在屏幕中央；那里已经有画，就放到旁边的空处。
    @discardableResult
    func quick(_ shape: Sketch.Shape, color: String?, text: String?, percent: Int) -> Sketch? {
        let k = CGFloat(min(300, max(20, percent))) / 100
        var s = Sketch(id: UUID(), name: unused(Self.label(shape)), shape: shape, color: color ?? Self.colors[shape] ?? "blue",
                       text: text ?? "", strokes: Sketch.outline(shape, size: 330 * k), center: .zero, size: 52 * k)
        s.place(at: free(for: s.bounds.size))
        return put(s, redraw: true) ? s : nil
    }

    /// 模型给出的一笔。同名的就是改它：没说的部分照旧。
    func draw(_ p: [String: String], around anchor: CGRect?) -> Sketch? {
        func number(_ k: String) -> CGFloat? { p[k].flatMap(Double.init).map { CGFloat($0) } }
        func point(_ x: String, _ y: String) -> CGPoint? { if let a = number(x), let b = number(y) { CGPoint(x: a, y: b) } else { nil } }
        guard let shape = Sketch.Shape(rawValue: p["shape"] ?? "") else { return nil }
        let called = p["name"] ?? ""
        let old = called.isEmpty ? nil : items.last { $0.name == called }
        let same = old?.shape == shape
        let at = point("x", "y"), to = point("x2", "y2")
        let color = p["color"] ?? (same ? old?.color : nil) ?? Self.colors[shape] ?? "blue"
        let name = called.isEmpty ? unused(Self.label(shape)) : called
        let text = p["text"] ?? (same ? old?.text ?? "" : "")

        // 只改颜色、大小、位置：让原来那一笔变过去，不擦了重画。
        if same, var s = old, p["strokes"] == nil, anchor == nil, to == nil, p["text"] == nil || p["text"] == s.text {
            s.color = color
            if let size = number("size") { s.grow(shape == .text ? size / s.size : size / max(1, s.bounds.height)) }
            if let at, shape != .arrow, shape != .line { s.place(at: at) }
            return put(s, redraw: false) ? s : nil
        }
        var s = Sketch(id: UUID(), name: name, shape: shape, color: color, text: text, strokes: [], center: .zero,
                       size: shape == .text ? min(200, max(18, number("size") ?? (same ? old?.size : nil) ?? 44)) : 44)
        switch shape {
        case .path:
            guard let raw = p["strokes"], let list = try? JSONDecoder().decode([[CGFloat]].self, from: Data(raw.utf8)) else { return nil }
            s.strokes = list.map { flat in Sketch.resample(stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }, step: 24) }.filter { $0.count > 1 }
            guard !s.strokes.isEmpty else { return nil }
        case .arrow, .line:
            let tip = to ?? anchor.map { CGPoint(x: $0.midX, y: $0.maxY + 12) }
            if let tip {
                let from = at ?? old?.strokes.first?.first ?? CGPoint(x: tip.x + (tip.x > 1200 ? -190 : 190), y: tip.y + (tip.y > 700 ? -170 : 170))
                s.strokes = shape == .arrow ? Sketch.arrow(from, tip) : [Sketch.resample([from, tip])]
            } else {
                s.strokes = Sketch.outline(shape, size: number("size") ?? 300)
            }
        case .text: break
        case .box where anchor != nil: s.strokes = [Sketch.rounded(anchor!.insetBy(dx: -12, dy: -10))]
        case .circle where anchor != nil:
            let r = anchor!.insetBy(dx: -max(16, anchor!.width * 0.14), dy: -max(14, anchor!.height * 0.3))
            s.strokes = Sketch.outline(.circle, size: 2).map { $0.map { CGPoint(x: r.midX + $0.x * r.width / 2, y: r.midY + $0.y * r.height / 2) } }
        default: s.strokes = Sketch.outline(shape, size: number("size") ?? 300)
        }
        let natural = Sketch.box(s.strokes)
        if shape == .path || ((shape == .arrow || shape == .line) && (to != nil || anchor != nil)) || (anchor != nil && (shape == .box || shape == .circle)) {
            s.center = CGPoint(x: natural.midX, y: natural.midY)
        } else if let at {
            s.place(at: at)
        } else if let anchor {
            s.place(at: CGPoint(x: anchor.midX, y: anchor.maxY + s.bounds.height / 2 + 14))
        } else {
            s.place(at: old?.center ?? free(for: s.bounds.size))
        }
        if let old { drop([old.id]) }
        return put(s, redraw: true) ? s : nil
    }

    /// 改刚画的那一样。
    func restyle(color: String?, percent: Int, dx: Int, dy: Int) -> Sketch? {
        guard var s = items.last else { return nil }
        if let color { s.color = color }
        if percent != 100 { s.grow(CGFloat(min(400, max(25, percent))) / 100) }
        if dx != 0 || dy != 0 { s.place(at: CGPoint(x: s.center.x + CGFloat(dx), y: s.center.y + CGFloat(dy))) }
        return put(s, redraw: false) ? s : nil
    }

    /// 擦掉一样或全部，返回擦掉了几样。名字对不上就一样也不擦。
    @discardableResult
    public func erase(_ name: String? = nil, last: Bool = false) -> Int {
        let gone: [Sketch] = if last { items.suffix(1) } else if let name, !name.isEmpty { items.filter { $0.name == name } } else { items }
        drop(gone.map(\.id))
        return gone.count
    }

    private func put(_ s: Sketch, redraw: Bool) -> Bool {
        guard items.count < Self.limit || items.contains(where: { $0.id == s.id }), onChange(.draw(s, redraw: redraw)) else { return false }
        items.removeAll { $0.id == s.id }
        items.append(s)
        return true
    }

    private func drop(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        _ = onChange(.remove(ids))
    }

    private func unused(_ name: String) -> String {
        guard items.contains(where: { $0.name == name }) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { n in !self.items.contains { $0.name == n } }!
    }

    private func free(for size: CGSize) -> CGPoint {
        let taken = items.map { $0.bounds.insetBy(dx: -24, dy: -24) }
        let spots = [(800, 500), (1230, 500), (370, 500), (800, 800), (1230, 800), (370, 800), (1230, 240), (370, 240)].map { CGPoint(x: $0.0, y: $0.1) }
        return spots.first { p in
            let r = CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
            return !taken.contains { $0.intersects(r) }
        } ?? CGPoint(x: 800 + CGFloat(items.count % 5) * 36, y: 500 + CGFloat(items.count % 5) * 30)
    }
}

/// 画布单位和屏幕坐标（左上角为原点）之间的换算。
public struct SketchFrame: Equatable, Sendable {
    public let origin: CGPoint, scale: CGFloat
    public init(screen: CGRect) {
        scale = min(screen.width / Sketchpad.canvas.width, screen.height / Sketchpad.canvas.height)
        origin = CGPoint(x: screen.midX - Sketchpad.canvas.width * scale / 2, y: screen.midY - Sketchpad.canvas.height * scale / 2)
    }
    public func point(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }
    public func canvas(_ r: CGRect) -> CGRect {
        CGRect(x: (r.minX - origin.x) / scale, y: (r.minY - origin.y) / scale, width: r.width / scale, height: r.height / scale)
    }
}

extension TaskEngine {
    /// 画在哪一块屏幕上由界面决定；没有界面时按主屏算。
    func sketchFrame() -> SketchFrame { sketchScreen() }
}
