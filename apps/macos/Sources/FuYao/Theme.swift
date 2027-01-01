import AppKit
import SwiftUI

/// Shared pt measurements for the composer, settings and result inspectors.
enum Layout {
    static let unit: CGFloat = 4
    static let barWidth: CGFloat = 384
    static let barHeight: CGFloat = 50
    static let radius: CGFloat = 23
    static let control: CGFloat = 32
    static let row: CGFloat = 44
    static let inset: CGFloat = 16
    static let sidebar: CGFloat = 212
    static let page: CGFloat = 44
    /// 设置正文的宽度。再宽，标题和控件就离得太远。
    static let column: CGFloat = 620
    static let groupRadius: CGFloat = 14
    static let hairline: CGFloat = 0.5
}

extension Font {
    static let fyTitle = Font.system(size: 27, weight: .bold)
    static let fyHeading = Font.system(size: 16, weight: .semibold)
    static let fyBody = Font.system(size: 14)
    static let fyLabel = Font.system(size: 13, weight: .medium)
    static let fyCaption = Font.system(size: 12)
    static let fyNote = Font.system(size: 12)
    /// 设置里每一行的名字。常规字重，主次靠深浅和大小分，不靠一律加粗。
    static let fyRow = Font.system(size: 13.5)
}

/// Use semantic foreground/surface pairs for light and dark mode. Keep brand
/// petals constant. Only microphone state uses coral as its main indicator.
enum Ink {
    static let text = Color(light: 0x1D1D1F, dark: 0xF2F3F5)
    static let quiet = Color(light: 0x66666B, dark: 0xB7BAC4)
    static let accent = Color(light: 0x1B5CF0, dark: 0x8AAEFF)
    static let action = Color(light: 0x1B5CF0, dark: 0x2C61DF)
    static let inverse = Color(light: 0xFFFFFF, dark: 0x16171A)
    static let surface = Color(light: 0xFFFFFF, dark: 0x222326)
    static let canvas = Color(light: 0xFFFFFF, dark: 0x1B1C1E)
    /// 一组设置的底：平的一层，没有描边和影子。
    static let group = Color(light: 0xF5F5F7, dark: 0x27282B)
    /// 分段里选中的那一块。
    static let thumb = Color(light: 0xFFFFFF, dark: 0x5B5D63)
    static let rail = Color(light: 0xF7F7F9, dark: 0x202125)
    static let glass = Color(light: 0xFCFCFD, dark: 0x1D1E21)
    static let live = Color(light: 0xCD3448, dark: 0xFF7682)
    static let mark = Color(light: 0x875009, dark: 0xFFC065)
    static let amber = Color(hex: 0xF2A33A)
    static let danger = Color(light: 0xBC3241, dark: 0xFF8790)
    static let dangerFill = Color(hex: 0xBC3241)
    static let shade = Color(light: 0x17243D, dark: 0x000000)
    static let hair = text.opacity(0.10)
    static let wash = text.opacity(0.052)
    static let tint = accent.opacity(0.10)
    static let outline = Color(light: 0x040817, dark: 0xFFFFFF).opacity(0.12)
    static let success = Color(light: 0x137153, dark: 0x5DD7A3)
    static let wind = LinearGradient(colors: [petal(1), petal(2)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static func petal(_ i: Int) -> Color { Color(hex: Petal.all[i].hex) }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

extension Animation {
    /// 展开与重排：起得快，落得稳，不回弹。
    static let unfurl = Animation.spring(response: 0.34, dampingFraction: 0.94)
    static let swift = Animation.spring(response: 0.22, dampingFraction: 1)
}

/// 胶囊按钮。主操作蓝色实底，其余只在悬停时显底。
struct PillButton: ButtonStyle {
    enum Kind { case plain, soft, primary, danger, quiet }
    var kind = Kind.plain

    func makeBody(configuration: Configuration) -> some View { Face(kind: kind, configuration: configuration) }

    private struct Face: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var still
        @State private var over = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: kind == .plain ? .regular : .medium))
                .foregroundStyle(kind == .primary || kind == .danger ? .white : kind == .quiet ? Ink.quiet : Ink.text)
                .padding(.horizontal, kind == .plain || kind == .quiet ? 11 : 14)
                .frame(height: 30)
                .background(fill, in: .capsule)
                .contentShape(.capsule)
                .scaleEffect(configuration.isPressed && !still ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.48)
                .onHover { over = $0 && enabled }
                .animation(.swift, value: over)
                .animation(.spring(response: 0.24, dampingFraction: 0.64), value: configuration.isPressed)
        }

        private var fill: AnyShapeStyle {
            switch kind {
            case .plain, .quiet: AnyShapeStyle(Ink.text.opacity(over ? 0.07 : 0))
            case .soft: AnyShapeStyle(Ink.text.opacity(over ? 0.115 : 0.07))
            case .primary: AnyShapeStyle(Ink.action.mix(with: .black, by: over ? 0.1 : 0))
            case .danger: AnyShapeStyle(Ink.dangerFill.mix(with: .black, by: over ? 0.1 : 0))
            }
        }
    }
}

/// 圆形图标按钮，悬停才显底。
struct RoundButton: ButtonStyle {
    var size: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View { Face(size: size, configuration: configuration) }

    private struct Face: View {
        let size: CGFloat
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var still
        @State private var over = false
        var body: some View {
            configuration.label
                .frame(width: size, height: size)
                .background(Ink.text.opacity(over ? 0.07 : 0), in: .circle)
                .contentShape(.circle)
                .scaleEffect(configuration.isPressed && !still ? 0.94 : 1)
                .opacity(enabled ? 1 : 0.45)
                .onHover { over = $0 }
                .animation(.swift, value: over).animation(.swift, value: configuration.isPressed)
        }
    }
}

/// Natural content height until it reaches the available display height.
struct BoundedScroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var height: CGFloat = 1

    var body: some View {
        ScrollView(.vertical) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = max(1, $0) }
        }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
        .frame(height: min(limit, height))
    }
}

/// 滚动条只在滚动时出现，细细一根，不占正文的位置。
struct SlimScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var place = Place()
    @State private var shown = false
    @State private var rest: Task<Void, Never>?

    private struct Place: Equatable { var top: CGFloat = 0, view: CGFloat = 1, all: CGFloat = 1 }

    var body: some View {
        ScrollView { content }
            .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
            .onScrollGeometryChange(for: Place.self) { Place(top: $0.contentOffset.y + $0.contentInsets.top, view: $0.containerSize.height, all: $0.contentSize.height) } action: { old, new in
                place = new
                guard old.top != new.top, new.all > new.view + 1 else { return }
                withAnimation(.easeOut(duration: 0.12)) { shown = true }
                rest?.cancel()
                rest = Task {
                    try? await Task.sleep(for: .milliseconds(800))
                    if !Task.isCancelled { withAnimation(.easeOut(duration: 0.35)) { shown = false } }
                }
            }
            .overlay(alignment: .topTrailing) {
                if place.all > place.view + 1 {
                    let track = place.view - 12, bar = max(34, track * place.view / place.all)
                    Capsule().fill(Ink.text.opacity(0.22)).frame(width: 5, height: bar)
                        .offset(y: 6 + (track - bar) * min(1, max(0, place.top / (place.all - place.view))))
                        .padding(.trailing, 4).opacity(shown ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // 下面还有内容时，底边淡出去。
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(place.all - place.view - place.top > 4 ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }
    }
}
