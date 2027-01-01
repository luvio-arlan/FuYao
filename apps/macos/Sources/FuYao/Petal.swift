// 由 scripts/brand.py 生成，不要手改。
import CoreGraphics

/// 标志里的一片花瓣：两条曲线，都从尖端走回共同的根部。
struct Petal: Sendable {
    let name: String
    let hex: UInt32
    let alpha: Double
    let tip: CGPoint
    let a: (CGPoint, CGPoint)
    let b: (CGPoint, CGPoint)

    /// 五片花瓣的根，也是转动与开合的轴心。
    static let base = CGPoint(x: 190, y: 314)
    static let box = CGRect(x: 41.5, y: 45, width: 373.5, height: 304.6)
    /// 从后往前叠放。
    static let all: [Petal] = [
        Petal(name: "听", hex: 0x4ABEF9, alpha: 0.8, tip: .init(x: 62, y: 314.5), a: (.init(x: 103.5, y: 291), .init(x: 170, y: 240.5)), b: (.init(x: 99.5, y: 357), .init(x: 157, y: 365.5))),
        Petal(name: "懂", hex: 0x4584F6, alpha: 0.86, tip: .init(x: 41.5, y: 216), a: (.init(x: 97, y: 225), .init(x: 258, y: 239)), b: (.init(x: 62, y: 298), .init(x: 128, y: 335.5))),
        Petal(name: "做", hex: 0x6F6BF6, alpha: 0.86, tip: .init(x: 101, y: 106), a: (.init(x: 180, y: 180), .init(x: 268.5, y: 266)), b: (.init(x: 75, y: 194.5), .init(x: 110, y: 291))),
        Petal(name: "核", hex: 0xEB6870, alpha: 0.86, tip: .init(x: 241, y: 45), a: (.init(x: 270, y: 207), .init(x: 285, y: 287.5)), b: (.init(x: 150, y: 117.5), .init(x: 138, y: 262))),
        Petal(name: "成", hex: 0xF2AB45, alpha: 0.87, tip: .init(x: 415, y: 85), a: (.init(x: 337, y: 270), .init(x: 282.5, y: 347.5)), b: (.init(x: 249.5, y: 110), .init(x: 171.5, y: 267))),
    ]

    /// 以根为原点的轮廓。
    func path(scale k: CGFloat) -> CGPath {
        func at(_ p: CGPoint) -> CGPoint { .init(x: (p.x - Self.base.x) * k, y: (p.y - Self.base.y) * k) }
        let p = CGMutablePath()
        p.move(to: at(tip))
        p.addCurve(to: .zero, control1: at(a.0), control2: at(a.1))
        p.addCurve(to: at(tip), control1: at(b.1), control2: at(b.0))
        p.closeSubpath()
        return p
    }

    /// 标志等比放进一块区域时的缩放与根的位置。
    static func fit(_ size: CGSize) -> (scale: CGFloat, base: CGPoint) {
        let k = min(size.width / box.width, size.height / box.height)
        return (k, .init(x: size.width / 2 + (base.x - box.midX) * k, y: size.height / 2 + (base.y - box.midY) * k))
    }
}
