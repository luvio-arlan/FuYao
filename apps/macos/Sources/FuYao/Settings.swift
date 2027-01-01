import AppKit
import FuYaoKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let engine: TaskEngine
    private let panel: PanelState
    private let navigation = SettingsRoute()
    var recenter: () -> Void = {}
    var showPanel: () -> Void = {}
    init(_ e: TaskEngine, panel: PanelState) {
        engine = e
        self.panel = panel
    }

    @discardableResult func startSample() -> Bool {
        guard panel.readyForSample, engine.idle, engine.startSample(.quotes) else { return false }
        window?.close()
        showPanel()
        return true
    }

    var number: Int { window?.windowNumber ?? 0 }

    func show(_ page: SettingsView.Page = .general) {
        navigation.go(page)
        if window == nil {
            let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 960, height: 780)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(934, visible.width), height: min(672, visible.height)),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.isMovableByWindowBackground = true
            w.contentMinSize = NSSize(width: 746, height: 500)
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("FuYao.settings")
            w.contentView = NSHostingView(rootView: SettingsView(
                engine: engine, panel: panel, recenter: recenter,
                startSample: { [weak self] in _ = self?.startSample() }, route: navigation))
            window = w
        }
        updateTitle()
        #if FUYAO_DEV
        if DevScript.quiet, let window {
            DevScript.park(window)
            return
        }
        #endif
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func updateTitle() { window?.title = L("扶摇设置", "FuYao Settings") }
    func windowWillClose(_ notification: Notification) {
        // Discard unsaved draft credentials and stop permission watches immediately.
        window?.contentView = nil
        window = nil
    }
    #if FUYAO_DEV
    func closeForReview() { window?.close() }
    func resize(_ size: CGSize) { window?.setContentSize(size) }
    #endif
}

@MainActor @Observable
final class SettingsRoute {
    var page: SettingsView.Page = .general
    var search = ""
    var revision = 0
    func go(_ p: SettingsView.Page) {
        if p == page { revision += 1 }
        page = p
        search = ""
    }
}

struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general, voice, models, web, habits, shortcuts, access, privacy
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: L("通用", "General")
            case .voice: L("语音", "Voice")
            case .models: L("模型", "Models")
            case .web: L("联网搜索", "Web Search")
            case .habits: L("常用操作", "Workflows")
            case .shortcuts: L("快捷键", "Shortcuts")
            case .access: L("权限", "Permissions")
            case .privacy: L("隐私与数据", "Privacy & Data")
            }
        }
        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .voice: "waveform"
            case .models: "square.stack.3d.up"
            case .web: "globe"
            case .habits: "arrow.triangle.2.circlepath"
            case .shortcuts: "keyboard"
            case .access: "hand.raised"
            case .privacy: "lock"
            }
        }
        func matches(_ value: String) -> Bool {
            let keywords = switch self {
            case .general: "通用 general language interface 语言 english 中文 速度 指针 收小 鼠标 位置 唤起 pace pointer panel takeover"
            case .voice: "voice language speech 音色 声音 语音 朗读 麦克风 识别 听写 说话 dictation microphone tts"
            case .web: "联网搜索 资料 查阅 摘要 来源 维基百科 网络 web search internet sources Brave SearXNG Wikipedia"
            case .models: "models 模型 接入 订阅 账号 服务 密钥 协议 本机 key provider login openai chatgpt deepseek ollama claude api"
            case .habits: "workflows habits automation learning 快捷指令 操作 学会 记录 记忆"
            case .shortcuts: "shortcuts keyboard esc 键盘 快捷键 按键 唤起 叫停"
            case .access: "permissions access 权限 录屏 画面 麦克风 辅助功能 授权 control screen microphone"
            case .privacy: "privacy data sharing trust 隐私 数据 账本 脱敏 敏感 外发 云端 说明 指令 instructions"
            }
            return value.isEmpty || title.localizedCaseInsensitiveContains(value) || keywords.localizedCaseInsensitiveContains(value)
        }
    }

    let engine: TaskEngine
    let panel: PanelState
    let recenter: () -> Void
    let startSample: () -> Void
    @Bindable var route: SettingsRoute
    @FocusState private var searchFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Namespace private var space
    private var filter: String { route.search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matches: [Page] { Page.allCases.filter { $0.matches(filter) } }

    var body: some View {
        let language = Prefs.shared.language
        HStack(spacing: 0) {
            rail
            Ink.hair.frame(width: Layout.hairline)
            content
                .id("\(route.page.rawValue)-\(language.rawValue)-\(route.revision)")
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: still ? 0 : 7)), removal: .opacity))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Ink.canvas)
        }
        .environment(\.locale, language.locale)
        .animation(still ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: route.page)
        .frame(minWidth: 746, minHeight: 500)
        .ignoresSafeArea()
        .foregroundStyle(Ink.text).tint(Ink.accent)
        .background {
            Button("") { searchFocus = true }.keyboardShortcut("f").hidden().accessibilityHidden(true)
        }
        .onExitCommand {
            if !route.search.isEmpty || searchFocus {
                route.search = ""
                searchFocus = false
            } else { NSApp.keyWindow?.performClose(nil) }
        }
    }

    @ViewBuilder private var content: some View {
        switch route.page {
        case .general: GeneralPage(engine: engine, prefs: .shared, recenter: recenter)
        case .voice: VoicePage(engine: engine, prefs: .shared)
        case .models: ModelsPage(store: engine.models)
        case .web: SearchPage(prefs: .shared)
        case .habits: HabitsPage(engine: engine)
        case .shortcuts: ShortcutsPage(prefs: .shared)
        case .access: AccessPage(engine: engine, panel: panel, startSample: startSample, models: { route.go(.models) })
        case .privacy: PrivacyPage(engine: engine, store: engine.models, prefs: .shared)
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Bloom(mood: .rest).frame(width: 30, height: 26).accessibilityHidden(true)
                Text(L("扶摇", "FuYao")).font(.system(size: 18, weight: .semibold))
            }.padding(.leading, 9).padding(.bottom, 18)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.quiet).accessibilityHidden(true)
                TextField(L("搜索设置", "Search settings"), text: $route.search)
                    .textFieldStyle(.plain)
                    .focused($searchFocus)
                    .onSubmit { if let p = matches.first { select(p) } }
                if !route.search.isEmpty {
                    Button { route.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Ink.quiet)
                        .accessibilityLabel(L("清空搜索", "Clear search"))
                }
            }
            .font(.system(size: 13)).padding(.horizontal, 9).frame(height: 30)
            .background(searchFocus ? Ink.surface : Ink.text.opacity(0.055), in: .rect(cornerRadius: 9, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Ink.accent.opacity(searchFocus ? 0.7 : 0), lineWidth: 1.5) }
            .animation(.swift, value: searchFocus)
            .padding(.horizontal, 3).padding(.bottom, 18)
            ScrollView {
                VStack(spacing: 2) {
                    if matches.isEmpty {
                        Text(L("没有匹配的设置", "No matching settings")).foregroundStyle(Ink.quiet).padding(.vertical, 10)
                    }
                    ForEach(matches) { p in
                        if p == .access && filter.isEmpty {
                            Ink.hair.frame(height: Layout.hairline).padding(.horizontal, 9).padding(.vertical, 12)
                        }
                        Tab(p: p, on: p == route.page, space: space) { select(p) }
                            .keyboardShortcut(KeyEquivalent(Character("\((Page.allCases.firstIndex(of: p) ?? 0) + 1)")), modifiers: .command)
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
            Text(verbatim: "\(AppBuild.version) (\(AppBuild.number))" +
                 (AppBuild.revision.isEmpty ? "" : "  ·  \(AppBuild.revision.prefix(8))"))
                .font(.fyCaption).foregroundStyle(Ink.quiet)
                .lineLimit(1).monospacedDigit().textSelection(.enabled)
                .help(AppBuild.revision.isEmpty ? L("本机构建", "Local build") : AppBuild.revision)
                .padding(.leading, 12).padding(.bottom, 19)
        }
        .padding(.top, 54).padding(.horizontal, 13)
        .frame(width: Layout.sidebar)
        .background { Pane().overlay(Ink.rail.opacity(solid ? 1 : 0.72)).ignoresSafeArea() }
    }

    private func select(_ p: Page) {
        searchFocus = false
        route.go(p)
    }

    private struct Tab: View {
        let p: Page
        let on: Bool
        let space: Namespace.ID
        let tap: () -> Void
        @State private var over = false
        var body: some View {
            Button(action: tap) {
                HStack(spacing: 10) {
                    Image(systemName: p.symbol)
                        .font(.system(size: 13.5))
                        .foregroundStyle(on ? Ink.accent : Ink.quiet)
                        .frame(width: 20).accessibilityHidden(true)
                    Text(p.title).font(.system(size: 13.5, weight: on ? .medium : .regular))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9).frame(height: 32)
                .background {
                    // 选中的那块滑过去，不是一处灭一处亮。
                    if on { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.text.opacity(0.065)).matchedGeometryEffect(id: "tab", in: space) }
                    else if over { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.text.opacity(0.035)) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).onHover { over = $0 }
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

/// Shared settings components. Keep labels aligned across rows and let descriptions wrap.
struct Sheet<C: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let content: C
    var body: some View {
        SlimScroll {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.fyTitle).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).font(.fyBody).foregroundStyle(Ink.quiet).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                content
            }
            .frame(maxWidth: Layout.column, alignment: .leading)
            .padding(.horizontal, Layout.page).padding(.top, 50).padding(.bottom, 44)
            .frame(maxWidth: .infinity)
        }
    }
}

/// 侧边栏用系统自己的材质，透一点窗口后面的颜色。
private struct Pane: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        (v.material, v.blendingMode, v.state) = (.sidebar, .behindWindow, .active)
        return v
    }
    func updateNSView(_: NSVisualEffectView, context _: Context) {}
}

/// 一组的小标题。
struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold))
            .padding(.leading, 1).accessibilityAddTraits(.isHeader)
    }
}

/// 卡片下面的一句说明。一组只留一句。
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.fyNote).foregroundStyle(Ink.quiet).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 1)
    }
}

/// 某一项的详细页：返回、图标、名字、一句状态，右边只有一个最要紧的按钮。
struct DetailSheet<A: View, C: View>: View {
    let parent: String
    let icon: String
    let title: String
    let detail: String
    let back: () -> Void
    @ViewBuilder let action: A
    @ViewBuilder let content: C

    var body: some View {
        SlimScroll {
            VStack(alignment: .leading, spacing: 24) {
                Button(action: back) {
                    HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)); Text(parent) }.foregroundStyle(Ink.quiet)
                }.buttonStyle(PillButton()).padding(.leading, -12).padding(.bottom, -6).keyboardShortcut(.escape, modifiers: [])
                HStack(spacing: 16) {
                    VendorTile(id: icon, size: 54)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.fyTitle).accessibilityAddTraits(.isHeader)
                        Text(detail).font(.system(size: 13)).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    action
                }
                content
            }
            .frame(maxWidth: Layout.column, alignment: .leading)
            .padding(.horizontal, Layout.page).padding(.top, 36).padding(.bottom, 44)
            .frame(maxWidth: .infinity)
        }
    }
}

/// 「使用中」。
struct InUse: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
            Text(L("使用中", "In use"))
        }.font(.fyLabel).foregroundStyle(Ink.accent).padding(.horizontal, 14).frame(height: 32).background(Ink.tint, in: .capsule).fixedSize()
    }
}

struct Block<C: View>: View {
    var name: String? = nil
    var inset: CGFloat = Layout.inset
    @ViewBuilder let content: C
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let name {
                Heading(name)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { list in
                    ForEach(list) { v in
                        v
                        if v.id != list.last?.id {
                            Ink.hair.frame(height: Layout.hairline).padding(.leading, inset).padding(.trailing, Layout.inset)
                        }
                    }
                }
            }
            .background(Ink.group, in: .rect(cornerRadius: Layout.groupRadius, style: .continuous))
            .clipShape(.rect(cornerRadius: Layout.groupRadius, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: Layout.groupRadius, style: .continuous)
                        .strokeBorder(Ink.quiet, lineWidth: 1).allowsHitTesting(false)
                }
            }
        }
    }
}

struct Row<C: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let control: C
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.fyRow).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.fyNote).foregroundStyle(Ink.quiet)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, Layout.inset).padding(.vertical, 10).frame(minHeight: 48)
        .accessibilityElement(children: .contain)
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String? = nil
    @Binding var value: Bool
    var body: some View {
        Row(title: title, detail: detail) {
            Flip(title: title, on: $value, hint: detail ?? "")
        }
    }
}
