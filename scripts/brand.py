#!/usr/bin/env python3
"""生成全部品牌图形：标志、中英字标、应用图标底稿、界面用的 Swift 曲线。
标志只有一处定义，就是下面的 PETALS；改这里再运行一次，各处一起更新。
用法：python3 scripts/brand.py
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRAND = ROOT / "Brand"

# 五片花瓣共用一个根。每片由两条三次曲线围成，都从尖端走回根部：
# (名称, 颜色, 不透明度, 尖端, 一侧的两个控制点, 另一侧的两个控制点)。从后往前叠放。
BASE = (190, 314)
PETALS = [
    ("听", "4ABEF9", 0.80, (62, 314.5), (103.5, 291), (170, 240.5), (99.5, 357), (157, 365.5)),
    ("懂", "4584F6", 0.86, (41.5, 216), (97, 225), (258, 239), (62, 298), (128, 335.5)),
    ("做", "6F6BF6", 0.86, (101, 106), (180, 180), (268.5, 266), (75, 194.5), (110, 291)),
    ("核", "EB6870", 0.86, (241, 45), (270, 207), (285, 287.5), (150, 117.5), (138, 262)),
    ("成", "F2AB45", 0.87, (415, 85), (337, 270), (282.5, 347.5), (249.5, 110), (171.5, 267)),
]


def cubic(p0, a, b, p1, t):
    u = 1 - t
    return tuple(u**3 * p0[i] + 3 * u * u * t * a[i] + 3 * u * t * t * b[i] + t**3 * p1[i] for i in (0, 1))


def bounds():
    pts = [cubic(tip, *side, BASE, i / 64) for _, _, _, tip, a, b, c, d in PETALS for side in ((a, b), (c, d)) for i in range(65)]
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys)


BOX = bounds()
f = lambda v: f"{v:.1f}".rstrip("0").rstrip(".")
pt = lambda p: f"{f(p[0])} {f(p[1])}"


def outline(tip, a, b, c, d):
    return f"M{pt(tip)}C{pt(a)} {pt(b)} {pt(BASE)}C{pt(d)} {pt(c)} {pt(tip)}Z"


def mark(mono=None):
    """单色版沿用同样的叠放：半透明相交，花瓣仍然分得开。"""
    return "".join(
        f'<path fill="#{mono or color}" fill-opacity="{0.62 if mono else alpha}" d="{outline(*rest)}"/>' for _, color, alpha, *rest in PETALS
    )


def placed(w, h, frac, mono=None, ox=0.0, oy=0.0):
    k = min(w / BOX[2], h / BOX[3]) * frac
    tx, ty = ox + w / 2 - (BOX[0] + BOX[2] / 2) * k, oy + h / 2 - (BOX[1] + BOX[3] / 2) * k
    return f'<g transform="translate({tx:.2f} {ty:.2f}) scale({k:.4f})">{mark(mono)}</g>'


def svg(name, w, h, body, px=None):
    (BRAND / name).write_text(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{px or w}" height="{h * (px or w) // w}" viewBox="0 0 {w} {h}">\n<title>FuYao 扶摇</title>\n{body}\n</svg>\n', "utf-8")


# 字标：等线圆头，按笔画自绘，不含任何字体文件的轮廓。
LATIN = {
    "F": (60, "M56 9H9V95M9 51H48"),
    "u": (66, "M9 37V67Q9 95 32 95Q55 95 55 67M55 37V95"),
    "Y": (72, "M6 9L36 54L66 9M36 54V95"),
    "a": (72, "M61 37V95M61 66A26 29 0 1 1 61 65.9"),
    "o": (70, "M35 37A27 29 0 1 1 34.9 37"),
}
HAND = "M7 30H41M25 8V80Q25 91 12 87M6 62L42 50"
HAN = {
    "扶": HAND + "M57 29H93M52 52H98M74 9V46Q72 74 51 91M76 54Q82 77 99 91",
    "摇": HAND + "M90 9Q73 16 52 16M54 27L58 37M71 25L74 35M91 25L85 37M59 43Q56 50 51 54M57 49H91M48 65H97M72 49V88M54 75V88H91V75",
}


def word(ink):
    x, out = 0.0, []
    for ch in "FuYao":
        w, d = LATIN[ch]
        out.append(f'<path transform="translate({x:.1f} 0)" stroke-width="10.5" d="{d}"/>')
        x += w + (4 if ch != "Y" else -4)
    x += 26
    for ch in "扶摇":
        out.append(f'<path transform="translate({x:.1f} 0)" stroke-width="8" d="{HAN[ch]}"/>')
        x += 112
    return f'<g fill="none" stroke="{ink}" stroke-linecap="round" stroke-linejoin="round" transform="translate(158 22) scale(.76)">{"".join(out)}</g>'


SURFACE = """<defs><linearGradient id="day" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#F0F4FC"/></linearGradient></defs>"""


def swift():
    p = lambda q: f".init(x: {f(q[0])}, y: {f(q[1])})"
    rows = "\n".join(
        f'        Petal(name: "{n}", hex: 0x{color}, alpha: {alpha}, tip: {p(tip)}, a: ({p(a)}, {p(b)}), b: ({p(c)}, {p(d)})),'
        for n, color, alpha, tip, a, b, c, d in PETALS)
    return f"""// 由 scripts/brand.py 生成，不要手改。
import CoreGraphics

/// 标志里的一片花瓣：两条曲线，都从尖端走回共同的根部。
struct Petal: Sendable {{
    let name: String
    let hex: UInt32
    let alpha: Double
    let tip: CGPoint
    let a: (CGPoint, CGPoint)
    let b: (CGPoint, CGPoint)

    /// 五片花瓣的根，也是转动与开合的轴心。
    static let base = CGPoint(x: {f(BASE[0])}, y: {f(BASE[1])})
    static let box = CGRect(x: {f(BOX[0])}, y: {f(BOX[1])}, width: {f(BOX[2])}, height: {f(BOX[3])})
    /// 从后往前叠放。
    static let all: [Petal] = [
{rows}
    ]

    /// 以根为原点的轮廓。
    func path(scale k: CGFloat) -> CGPath {{
        func at(_ p: CGPoint) -> CGPoint {{ .init(x: (p.x - Self.base.x) * k, y: (p.y - Self.base.y) * k) }}
        let p = CGMutablePath()
        p.move(to: at(tip))
        p.addCurve(to: .zero, control1: at(a.0), control2: at(a.1))
        p.addCurve(to: at(tip), control1: at(b.1), control2: at(b.0))
        p.closeSubpath()
        return p
    }}

    /// 标志等比放进一块区域时的缩放与根的位置。
    static func fit(_ size: CGSize) -> (scale: CGFloat, base: CGPoint) {{
        let k = min(size.width / box.width, size.height / box.height)
        return (k, .init(x: size.width / 2 + (base.x - box.midX) * k, y: size.height / 2 + (base.y - box.midY) * k))
    }}
}}
"""


def main():
    svg("FuYao-Mark.svg", 1024, 1024, placed(1024, 1024, 0.88))
    svg("FuYao-Mark-Mono.svg", 1024, 1024, placed(1024, 1024, 0.88, "1D1D1F"))
    svg("FuYao-Mark-White.svg", 1024, 1024, placed(1024, 1024, 0.88, "FFFFFF"))
    svg("FuYao-Wordmark.svg", 630, 120, placed(144, 120, 0.94, ox=2) + word("#1D1D1F"), px=1260)
    svg("FuYao-Wordmark-White.svg", 630, 120, placed(144, 120, 0.94, "FFFFFF", ox=2) + word("#FFFFFF"), px=1260)
    svg("FuYao-AppIcon.svg", 1024, 1024, SURFACE + '<rect x="100" y="100" width="824" height="824" rx="190" fill="url(#day)"/>' + placed(824, 824, 0.80, ox=97, oy=93))
    (ROOT / "apps/macos/Sources/FuYao/Petal.swift").write_text(swift(), "utf-8")
    print("标志外框", [round(v) for v in BOX])


if __name__ == "__main__":
    main()
