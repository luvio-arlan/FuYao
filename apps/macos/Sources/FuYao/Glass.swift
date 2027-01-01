import SwiftUI

/// 玻璃。系统的液态玻璃打底，上面按需要加一层奶白，再描一圈左上亮、右下回光的边。
/// 字多的时候奶白厚一些，空着的时候薄一些：先读得清，再谈透不透。
struct Glass: ViewModifier {
    let radius: CGFloat
    var milk = 0.5
    var lift = 1.0

    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let high = contrast == .increased
        content
            .background {
                if solid || high {
                    shape.fill(Ink.glass)
                } else {
                    // 系统玻璃自己会描一圈深色细线，往里收一点藏到奶白下面，边才干净。
                    ZStack {
                        Color.clear.glassEffect(.regular, in: shape.inset(by: 1))
                        shape.fill(Ink.glass.opacity(max(scheme == .dark ? 0.58 : 0.66, milk)))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(high ? Ink.quiet : .white.opacity(scheme == .dark ? 0.13 : 0.74),
                                   lineWidth: high ? 1.25 : 0.85)
                    .allowsHitTesting(false)
            }
            .shadow(color: Ink.shade.opacity(0.10 * lift), radius: 1.3, y: 0.5)
            .shadow(color: Ink.shade.opacity((scheme == .dark ? 0.30 : 0.14) * lift), radius: 18 * lift, y: 7 * lift)
    }
}

/// 浮出来的菜单：几乎不透的白，细边，柔影。字多的小东西不做透明，底下花花绿绿的看不清。
struct Leaf: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(Ink.surface, in: shape)
            .overlay { shape.strokeBorder(contrast == .increased ? Ink.quiet : Ink.text.opacity(0.08), lineWidth: contrast == .increased ? 1.25 : 0.75).allowsHitTesting(false) }
            .compositingGroup()
            .shadow(color: Ink.shade.opacity(0.08), radius: 1.5, y: 0.5)
            .shadow(color: Ink.shade.opacity(0.16), radius: 20, y: 9)
    }
}

extension View {
    func leaf(_ radius: CGFloat) -> some View { modifier(Leaf(radius: radius)) }
    func glass(_ radius: CGFloat, milk: Double = 0.5, lift: Double = 1) -> some View { modifier(Glass(radius: radius, milk: milk, lift: lift)) }
}

/// 厂商自己的图标。随应用附带，不联网取。
@MainActor
enum Vendor {
    private static var cache: [String: NSImage] = [:]
    static func image(_ id: String) -> NSImage? {
        let id = id == "chatgpt" ? "openai" : id
        if let i = cache[id] { return i }
        guard let u = Bundle.main.url(forResource: id, withExtension: "svg", subdirectory: "Vendors"), let i = NSImage(contentsOf: u) else { return nil }
        cache[id] = i
        return i
    }
}

struct VendorIcon: View {
    let id: String
    var size: CGFloat = 20

    var body: some View {
        if let i = Vendor.image(id) { Image(nsImage: i).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size) } else {
            Image(systemName: "cube").font(.system(size: size * 0.8, weight: .medium)).foregroundStyle(Ink.quiet).frame(width: size, height: size)
        }
    }
}

/// 图标底座：平的白底，细边。
struct VendorTile: View {
    let id: String
    var size: CGFloat = 44

    var body: some View {
        VendorIcon(id: id, size: size * 0.56)
            .frame(width: size, height: size)
            .background(.white, in: .rect(cornerRadius: size * 0.27, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(Ink.text.opacity(0.09), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}
