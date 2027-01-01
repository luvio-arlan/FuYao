import AppKit
import FuYaoKit
import SwiftUI

// 扶摇自己的控件：下拉、开关、分段、滑杆、输入框。
// 系统原生的那几样颜色和动作都跟不上，读屏和键盘照样按系统的规矩来。

// MARK: - 下拉

struct MenuItem: Identifiable {
    let id: AnyHashable
    var title: String
    var detail: String? = nil
    var icon: String? = nil
    var on = false
    /// 在它上面画一条分隔线。
    var apart = false
    /// 右边淡淡地写着的快捷键。
    var key: String? = nil
    let action: @MainActor () -> Void

    var height: CGFloat { detail == nil ? 32 : 46 }
}

/// 点一下，从按钮底下展开一张浅色玻璃。上下键走、回车选、打字跳、Esc 收。
struct DropMenu<Label: View>: View {
    let title: String
    let items: () -> [MenuItem]
    @ViewBuilder let label: (Bool) -> Label
    @State private var anchor = MenuAnchor()
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Button {
            if open { anchor.close() } else { show() }
        } label: { label(open) }
        .background { AnchorView(anchor: anchor) }
        .accessibilityLabel(title)
        .accessibilityActions { ForEach(items()) { i in Button(i.title) { i.action() } } }
        .onDisappear { anchor.close() }
        #if FUYAO_DEV
        .onReceive(NotificationCenter.default.publisher(for: .init("fuyao.dev.menu"))) { if $0.object as? String == title { show() } }
        #endif
    }

    private func show() {
        open = anchor.open(items(), title: title, still: still) { open = false }
    }
}

/// 从几样里选一样。
struct DropPick<T: Hashable>: View {
    let title: String
    let options: [(String, T)]
    @Binding var pick: T
    let note: (T) -> String?
    @State private var over = false
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, _ options: [(String, T)], pick: Binding<T>, note: @escaping (T) -> String? = { _ in nil }) {
        (self.title, self.options, _pick, self.note) = (title, options, pick, note)
    }

    private var current: String { options.first { $0.1 == pick }?.0 ?? "" }

    var body: some View {
        DropMenu(title: title) {
            options.map { o in MenuItem(id: o.1, title: o.0, detail: note(o.1), on: o.1 == pick) { pick = o.1 } }
        } label: { open in
            HStack(spacing: 6) {
                Text(current).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    .contentTransition(.opacity).animation(.swift, value: current)
                Chevron(open: open)
            }
            .foregroundStyle(open || over ? Ink.text : Ink.quiet)
            .padding(.leading, 10).padding(.trailing, 8).frame(height: 28)
            .background(Ink.text.opacity(open ? 0.09 : over ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
            // 平时没有底色，字要和别的控件在右边对齐。
            .padding(.trailing, -8)
            .onHover { over = $0 && enabled }
            .animation(.swift, value: over)
        }
        .buttonStyle(Press())
        .accessibilityValue(current)
        .accessibilityAdjustableAction { d in
            guard let i = options.firstIndex(where: { $0.1 == pick }) else { return }
            let n = d == .increment ? i + 1 : i - 1
            if options.indices.contains(n) { pick = options[n].1 }
        }
        .fixedSize()
        .frame(maxWidth: 280, alignment: .trailing)
    }
}

/// 一个会翻过来的小箭头。
struct Chevron: View {
    var open = false
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.quiet)
            .rotationEffect(.degrees(open ? 180 : 0))
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: open)
            .accessibilityHidden(true)
    }
}

struct Press: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !still ? 0.965 : 1)
            .opacity(enabled ? 1 : 0.48)
            .animation(.spring(response: 0.24, dampingFraction: 0.66), value: configuration.isPressed)
    }
}

@MainActor @Observable
private final class MenuModel {
    var items: [MenuItem]
    var hot: AnyHashable?
    var open = false
    /// 刚点中的那一项，先闪一下再收。
    var chosen: AnyHashable?
    /// 键盘走动时才跟着滚，鼠标指着时不动。
    var follow = false
    let upward: Bool
    let header: AnyView?
    let headroom: CGFloat
    init(_ items: [MenuItem], upward: Bool, header: AnyView?, headroom: CGFloat) { (self.items, self.upward, self.header, self.headroom) = (items, upward, header, headroom) }
}

private struct AnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context _: Context) -> NSView {
        let v = NSView()
        anchor.view = v
        return v
    }
    func updateNSView(_ v: NSView, context _: Context) { anchor.view = v }
}

@MainActor
final class MenuAnchor {
    weak var view: NSView?
    var isOpen: Bool { window != nil }
    private var window: NSPanel?
    private var model: MenuModel?
    private var watches: [Any] = []
    private var ended: () -> Void = {}
    private var typed = ("", 0.0)
    private static let pad: CGFloat = 34
    private static weak var current: MenuAnchor?
    #if FUYAO_DEV
    /// 走查时从脚本里打开某一个。
    static var number: Int { current?.window?.windowNumber ?? 0 }
    static func drive(_ key: Int) { _ = current?.key(UInt16(key), "") }
    #endif

    private final class MenuPanel: NSPanel { override var canBecomeKey: Bool { false } }

    /// `header` 是菜单顶上自己画的一块；`leading` 让菜单从按钮左边对齐。
    func open(_ items: [MenuItem], title: String, still: Bool, header: AnyView? = nil, headroom: CGFloat = 0, least: CGFloat = 0, leading: Bool = false, ended: @escaping () -> Void) -> Bool {
        guard let view, let host = view.window, !items.isEmpty, let screen = host.screen ?? NSScreen.main else { return false }
        Self.current?.close()
        let at = host.convertToScreen(view.convert(view.bounds, to: nil)), v = screen.visibleFrame
        let natural = items.reduce(12 + headroom) { $0 + $1.height + ($1.apart ? 9 : 0) }
        let below = at.minY - v.minY - 10, above = v.maxY - at.maxY - 10
        let upward = below < min(natural, 220) && above > below
        let height = min(natural, 356 + headroom, max(120, upward ? above : below))
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold), small = NSFont.systemFont(ofSize: 11.5)
        let text = items.map { i in
            max((i.title as NSString).size(withAttributes: [.font: font]).width, ((i.detail ?? "") as NSString).size(withAttributes: [.font: small]).width) + (i.icon == nil ? 0 : 24) + (i.key == nil ? 0 : 58)
        }.max() ?? 0
        let width = min(360, max(at.width, least, ceil(text) + 72))
        let x = min(max(leading ? at.minX - 8 : at.maxX - width, v.minX + 8), v.maxX - width - 8)
        let y = upward ? at.maxY + 6 : at.minY - 6 - height
        let p = Self.pad
        let w = MenuPanel(contentRect: CGRect(x: x - p, y: y - p, width: width + 2 * p, height: height + 2 * p), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .popUpMenu
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.appearance = host.effectiveAppearance
        let m = MenuModel(items, upward: upward, header: header, headroom: headroom)
        m.hot = items.first { $0.on }?.id
        w.contentView = PanelHost(rootView: MenuSheet(model: m, title: title, size: CGSize(width: width, height: height), pad: p, scrolls: natural > height) { [weak self] in self?.choose($0) })
        #if FUYAO_DEV
        if DevScript.quiet { DevScript.park(w) } else { w.orderFrontRegardless() }
        #else
        w.orderFrontRegardless()
        #endif
        (window, model, self.ended, Self.current) = (w, m, ended, self)
        watches = [
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                guard let self, e.window !== self.window else { return e }
                let inside = self.covers(e)
                self.close()
                // 再点一次按钮是收起，不该又打开；点在别处照常生效。
                return inside ? nil : e
            } as Any,
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self else { return e }
                return self.key(e.keyCode, e.charactersIgnoringModifiers ?? "") ? nil : e
            } as Any,
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() } as Any,
            NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                if let self, e.window !== self.window { self.close() }
                return e
            } as Any,
        ]
        withAnimation(still ? .easeOut(duration: 0.08) : .spring(response: 0.28, dampingFraction: 0.76)) { m.open = true }
        AccessibilityNotification.LayoutChanged(w).post()
        return true
    }

    private func covers(_ e: NSEvent) -> Bool {
        guard let view, e.window === view.window else { return false }
        return view.convert(view.bounds, to: nil).contains(e.locationInWindow)
    }

    private func choose(_ item: MenuItem) {
        guard let m = model, m.chosen == nil else { return }
        withAnimation(.easeOut(duration: 0.09)) { m.chosen = item.id }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            self?.close()
            item.action()
        }
    }

    /// 返回真表示这个键归菜单用了。
    private func key(_ code: UInt16, _ text: String) -> Bool {
        guard let m = model else { return false }
        let at = m.items.firstIndex { $0.id == m.hot }
        func go(_ i: Int) {
            m.follow = true
            withAnimation(.spring(response: 0.2, dampingFraction: 0.9)) { m.hot = m.items[(i + m.items.count) % m.items.count].id }
        }
        switch code {
        case 125: go((at ?? -1) + 1)
        case 126: go((at ?? m.items.count) - 1)
        case 115, 116: go(0)
        case 119, 121: go(m.items.count - 1)
        case 36, 76, 49: if let at { choose(m.items[at]) }
        case 53, 48: close()
        default:
            guard let c = text.first, c.isLetter || c.isNumber else { return true }
            let now = CACurrentMediaTime()
            typed = (now - typed.1 < 0.9 ? typed.0 + String(c) : String(c), now)
            if let i = m.items.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(typed.0) }) { go(i) }
        }
        return true
    }

    func close() {
        guard let w = window, let m = model else { return }
        watches.forEach(NSEvent.removeMonitor)
        watches = []
        (window, model) = (nil, nil)
        if Self.current === self { Self.current = nil }
        ended()
        withAnimation(.easeIn(duration: 0.13)) { m.open = false }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            w.close()
        }
    }
}

private struct MenuSheet: View {
    let model: MenuModel
    let title: String
    let size: CGSize
    let pad: CGFloat
    let scrolls: Bool
    let choose: (MenuItem) -> Void
    @Namespace private var space

    var body: some View {
        VStack(spacing: 0) {
        if let header = model.header { header.frame(height: model.headroom) }
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.items) { item in
                        if item.apart { Ink.hair.frame(height: Layout.hairline).padding(.horizontal, 10).padding(.vertical, 4) }
                        row(item).id(item.id)
                    }
                }.padding(6)
            }
            .scrollDisabled(!scrolls).scrollIndicators(scrolls ? .automatic : .never)
            .onChange(of: model.hot) { _, id in if model.follow { withAnimation(.swift) { reader.scrollTo(id) } } }
            .onAppear { if scrolls, let hot = model.hot { reader.scrollTo(hot, anchor: .center) } }
        }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 15, style: .continuous))
        .leaf(15)
        .scaleEffect(x: model.open ? 1 : 0.94, y: model.open ? 1 : 0.72, anchor: model.upward ? .bottom : .top)
        .opacity(model.open ? 1 : 0)
        .blur(radius: model.open ? 0 : 5)
        .padding(pad)
        .foregroundStyle(Ink.text)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func row(_ item: MenuItem) -> some View {
        let hot = model.hot == item.id, chosen = model.chosen == item.id
        return Button { choose(item) } label: {
            HStack(spacing: 9) {
                if let icon = item.icon { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(hot ? Ink.accent : Ink.quiet).frame(width: 15) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13, weight: item.on ? .medium : .regular)).lineLimit(1).truncationMode(.middle)
                    if let detail = item.detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.quiet).lineLimit(1) }
                }
                Spacer(minLength: 6)
                if let key = item.key { Text(key).font(.system(size: 12)).foregroundStyle(Ink.quiet) }
                if item.on { Tick().transition(.opacity) }
            }
            .foregroundStyle(item.on || hot ? Ink.accent : Ink.text)
            .padding(.leading, 11).padding(.trailing, 10).frame(height: item.height)
            .background {
                if hot {
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(Ink.accent.opacity(chosen ? 0.2 : 0.1))
                        .matchedGeometryEffect(id: "hot", in: space)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            guard model.chosen == nil else { return }
            model.follow = false
            withAnimation(.spring(response: 0.2, dampingFraction: 0.88)) { if inside { model.hot = item.id } else if model.hot == item.id { model.hot = nil } }
        }
        .accessibilityAddTraits(item.on ? .isSelected : [])
    }
}

/// 自己画出来的勾，出现时一笔写完。
private struct Tick: View {
    @State private var drawn = false
    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: 1, y: 6))
            p.addLine(to: CGPoint(x: 4.6, y: 9.6))
            p.addLine(to: CGPoint(x: 11, y: 1.6))
        }
        .trim(from: 0, to: drawn ? 1 : 0)
        .stroke(Ink.accent, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
        .frame(width: 12, height: 11)
        .onAppear { withAnimation(.easeOut(duration: 0.24).delay(0.08)) { drawn = true } }
        .accessibilityHidden(true)
    }
}

// MARK: - 开关

/// 按住时滑钮先拉长，松开弹过去。纯色，不带光。
struct Flip: View {
    let title: String
    @Binding var on: Bool
    var hint = ""
    @State private var held = false
    @State private var over = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let knob: CGFloat = held && !still ? 29 : 24
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(Ink.text.opacity(over ? 0.2 : 0.15))
            Capsule().fill(Ink.action).opacity(on ? 1 : 0)
            Capsule().fill(.white).frame(width: knob, height: 18).padding(2)
        }
        .frame(width: 44, height: 22)
        .overlay { if contrast == .increased { Capsule().strokeBorder(Ink.quiet, lineWidth: 1) } }
        .overlay { if focused { Capsule().strokeBorder(Ink.accent.opacity(0.5), lineWidth: 2.5).padding(-3.5) } }
        .contentShape(.capsule)
        .onHover { over = $0 }
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            held = true
            // 拖过中线就翻过去。
            if abs(v.translation.width) > 9 { let to = v.translation.width > 0; if on != to { on = to } }
        }.onEnded { v in
            held = false
            if abs(v.translation.width) <= 9 { on.toggle() }
        })
        .focusable(interactions: .activate).focused($focused).focusEffectDisabled()
        .onKeyPress(.space) { on.toggle(); return .handled }
        .animation(still ? nil : .spring(response: 0.32, dampingFraction: 0.68), value: on)
        .animation(still ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: held)
        .animation(.swift, value: over)
        .accessibilityRepresentation { Toggle(title, isOn: $on).accessibilityHint(hint) }
    }
}

// MARK: - 分段

/// 选中的那块会滑过去，也可以按住拖着选。
struct Segments<T: Hashable>: View {
    let title: String
    let options: [(String, T)]
    @Binding var pick: T
    @State private var frames: [Int: CGRect] = [:]
    @State private var over: Int?
    @State private var held = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let at = options.firstIndex { $0.1 == pick }
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                Text(o.0).font(.system(size: 12.5, weight: i == at ? .medium : .regular))
                    .foregroundStyle(i == at || over == i ? Ink.text : Ink.quiet)
                    .padding(.horizontal, 14).frame(height: 24)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("segments")) } action: { frames[i] = $0 }
                    .onHover { over = $0 ? i : over == i ? nil : over }
            }
        }
        .background(alignment: .topLeading) {
            if let at, let f = frames[at] {
                Capsule().fill(Ink.thumb)
                    .shadow(color: Ink.shade.opacity(0.12), radius: 1.5, y: 0.5)
                    .frame(width: f.width, height: f.height)
                    .scaleEffect(held && !still ? 0.95 : 1)
                    .offset(x: f.minX, y: f.minY)
            }
        }
        .coordinateSpace(.named("segments"))
        .padding(2)
        .background(Ink.text.opacity(0.065), in: .capsule)
        .overlay { if focused { Capsule().strokeBorder(Ink.accent.opacity(0.5), lineWidth: 2.5).padding(-3) } }
        .contentShape(.capsule)
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            held = true
            if let i = frames.first(where: { $0.value.minX <= v.location.x - 2 && v.location.x - 2 < $0.value.maxX })?.key, options[i].1 != pick { pick = options[i].1 }
        }.onEnded { _ in held = false })
        .focusable(interactions: .activate).focused($focused).focusEffectDisabled()
        .onMoveCommand { d in
            guard let at else { return }
            let n = d == .right ? at + 1 : d == .left ? at - 1 : at
            if options.indices.contains(n) { pick = options[n].1 }
        }
        .animation(still ? nil : .spring(response: 0.32, dampingFraction: 0.74), value: pick)
        .animation(still ? nil : .swift, value: held)
        .animation(.swift, value: over)
        .fixedSize()
        .accessibilityRepresentation {
            Picker(title, selection: $pick) { ForEach(Array(options.enumerated()), id: \.offset) { _, o in Text(o.0).tag(o.1) } }
        }
    }
}

// MARK: - 滑杆

struct Dial: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    @State private var held = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private func set(_ v: Double) {
        let n = min(range.upperBound, max(range.lowerBound, (v / step).rounded() * step))
        if abs(n - value) > step / 10 { value = n }
    }

    var body: some View {
        GeometryReader { g in
            let k = (value - range.lowerBound) / (range.upperBound - range.lowerBound), run = g.size.width - 18
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.text.opacity(0.1)).frame(height: 5)
                Capsule().fill(Ink.action).frame(width: 9 + run * k, height: 5)
                Circle().fill(.white).frame(width: 18, height: 18)
                    .shadow(color: Ink.shade.opacity(0.26), radius: held ? 5 : 2.5, y: 1)
                    .overlay { Circle().strokeBorder(focused ? Ink.accent.opacity(0.6) : Ink.hair, lineWidth: focused ? 2 : 0.5) }
                    .scaleEffect(held && !still ? 1.16 : 1).offset(x: run * k)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                held = true
                set(range.lowerBound + (v.location.x - 9) / run * (range.upperBound - range.lowerBound))
            }.onEnded { _ in held = false })
        }
        .frame(height: 24)
        .focusable(interactions: .activate).focused($focused).focusEffectDisabled()
        .onMoveCommand { d in if d == .right { set(value + step) } else if d == .left { set(value - step) } }
        .animation(still ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: value)
        .animation(still ? nil : .swift, value: held)
        .accessibilityRepresentation { Slider(value: $value, in: range, step: step) { Text(title) } }
    }
}

// MARK: - 输入框

struct Field: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View { configuration.textFieldStyle(.plain).modifier(FieldFace()) }
}

private struct FieldFace: ViewModifier {
    nonisolated init() {}
    @FocusState private var on: Bool
    @State private var over = false
    func body(content: Content) -> some View {
        content.font(.system(size: 13)).focused($on)
            .padding(.horizontal, 10).frame(height: 30)
            .background(Ink.surface, in: .rect(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(on ? Ink.accent.opacity(0.75) : Ink.text.opacity(over ? 0.22 : 0.13), lineWidth: on ? 1.5 : 0.75).allowsHitTesting(false)
            }
            .background { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Ink.accent.opacity(on ? 0.14 : 0)).padding(-3) }
            .onHover { over = $0 }
            .animation(.easeOut(duration: 0.16), value: on).animation(.swift, value: over)
    }
}
