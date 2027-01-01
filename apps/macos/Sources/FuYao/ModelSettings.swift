import AppKit
import FuYaoKit
import SwiftUI

struct ModelsPage: View {
    @Bindable var store: ModelStore
    @State private var open: ModelProfile?
    @State private var all = false
    @Environment(\.accessibilityReduceMotion) private var still
    /// 没接上的里面，先摆最常用的。
    private static let order = ["chatgpt", "openai", "claude", "anthropic", "deepseek", "qwen"]
    private var local: ModelProfile { store.list.first(where: \.onDevice) ?? .native }
    private var fresh: [ModelProfile] {
        let used = Set(store.ready.map(\.id))
        let rest = store.list.filter { !used.contains($0.id) && !$0.onDevice }
        return rest.sorted { rank($0) < rank($1) }
    }
    private func rank(_ p: ModelProfile) -> Int {
        (Self.order.firstIndex(of: p.id) ?? 50) * 100 + (store.list.firstIndex { $0.id == p.id } ?? 0)
    }

    var body: some View {
        Group {
            if open?.onDevice == true, let pack = store.onDevicePack {
                LocalModelPage(store: store, pack: pack) { open = nil }
            } else if let p = open {
                ModelDetail(store: store, draft: p) { open = nil }.id(p.id)
            } else { overview }
        }
        .transition(.opacity)
        .animation(still ? nil : .spring(response: 0.3, dampingFraction: 0.9), value: open?.id)
        #if FUYAO_DEV
        .onAppear {
            if let id = ProcessInfo.processInfo.environment["FUYAO_VENDOR"] {
                open = id == ModelProfile.native.id ? ModelProfile.native : store.list.first { $0.id == id }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("fuyao.dev.vendor"))) { n in
            let id = n.object as? String
            open = id == ModelProfile.native.id ? .native : store.list.first { $0.id == id }
        }
        #endif
    }

    private var overview: some View {
        Sheet(title: L("模型", "Models")) {
            if let notice = store.signOutNotice {
                HStack {
                    Text(notice).foregroundStyle(Ink.mark).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    PlanUsage()
                    Button { store.dismissSignOutNotice() } label: { Image(systemName: "xmark") }
                        .buttonStyle(RoundButton()).accessibilityLabel(L("关闭", "Dismiss"))
                }.font(.fyLabel)
            }
            VStack(alignment: .leading, spacing: 10) {
                // 点一行就换过去，齿轮才进详细页。
                Block(name: L("正在使用", "Current model"), inset: 68) {
                    ForEach(store.ready.filter { !$0.onDevice }) { p in
                        ModelRow(icon: p.id, title: p.short, detail: Self.source(p), on: p.id == store.activeId, pick: { store.use(p.id) }, tune: { open = p })
                    }
                    if let pack = store.onDevicePack, pack.installed || pack.isBusy {
                        ModelRow(icon: "qwen", title: local.short, detail: Self.hint(pack), on: store.active?.onDevice == true,
                                 pick: { if pack.installed { pack.use(in: store) } else { open = local } }, tune: { open = local })
                    }
                    ModelRow(icon: nil, title: L("仅本机指令", "Local commands only"), detail: L("控制应用和屏幕绘制，不用模型", "App control and drawing, no model"), on: store.activeId == nil, pick: { store.goOffline() }, tune: nil)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Heading(L("接入更多", "Add a model"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 10)], spacing: 10) {
                    // 收起时正好排满两行。
                    let offer = store.onDevicePack.map { !$0.installed && !$0.isBusy } ?? false
                    if offer {
                        ServiceCard(icon: "qwen", title: local.short, detail: L("本机 · 3 GB", "On this Mac · 3 GB")) { open = local }
                    }
                    ForEach(all ? fresh : Array(fresh.prefix(offer ? 4 : 5))) { p in
                        ServiceCard(icon: p.id, title: p.displayName + (p.id == "openai" ? " API" : ""), detail: Self.kind(p)) { open = p }
                    }
                    if all {
                        ServiceCard(icon: nil, title: L("自定义", "Custom"), detail: L("填地址和密钥", "Your own endpoint")) {
                            open = ModelProfile(id: "custom-\(UUID().uuidString)", name: "", dialect: .chat, baseUrl: "https://", model: "", vision: false)
                        }
                    } else {
                        ServiceCard(icon: nil, symbol: "ellipsis", title: L("更多服务", "More"), detail: L("国内外服务和本机模型", "Providers and local servers")) { withAnimation(still ? nil : .unfurl) { all = true } }
                    }
                }
            }
        }
    }

    /// 名字下面写它从哪来、怎么算钱。
    private static func source(_ p: ModelProfile) -> String {
        if p.plan { return L("ChatGPT · 用订阅额度", "ChatGPT · Your plan") }
        return p.displayName + " · " + (p.local ? L("本机服务", "Local server") : L("按量计费", "Pay as you go"))
    }

    private static func kind(_ p: ModelProfile) -> String {
        if p.plan { return L("用订阅登录", "Sign in with your plan") }
        return p.local ? L("本机服务", "Local server") : L("API 密钥", "API key")
    }

    private static func hint(_ pack: OnDevicePack) -> String {
        switch pack.stage {
        case .downloading(let f): L("正在下载 \(Int(f * 100))%", "Downloading \(Int(f * 100))%")
        case .copying: L("正在导入", "Importing")
        case .checking: L("正在校验", "Verifying")
        default: L("在这台 Mac 上运行", "Runs on this Mac")
        }
    }
}

struct PlanUsage: View {
    var body: some View {
        Link(L("管理用量", "Manage usage"), destination: ModelProfile.planUsage).foregroundStyle(Ink.accent)
    }
}

private struct Glyph: View {
    let icon: String?
    var fallback = "bolt"
    let size: CGFloat
    var body: some View {
        if let icon { VendorTile(id: icon, size: size) } else {
            Image(systemName: fallback).font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(Ink.accent)
                .frame(width: size, height: size).background(Ink.tint, in: .rect(cornerRadius: size * 0.27, style: .continuous)).accessibilityHidden(true)
        }
    }
}

/// 一行一个模型：点整行换用，右边齿轮细调。
private struct ModelRow: View {
    let icon: String?
    let title: String
    let detail: String
    let on: Bool
    let pick: () -> Void
    let tune: (() -> Void)?
    @State private var over = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: pick) {
                HStack(spacing: 14) {
                    Glyph(icon: icon, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                        Text(detail).font(.fyNote).foregroundStyle(Ink.quiet).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    ZStack {
                        Circle().strokeBorder(Ink.text.opacity(over ? 0.3 : 0.17), lineWidth: 1.5).opacity(on ? 0 : 1)
                        Circle().fill(Ink.action).scaleEffect(on ? 1 : 0.4).opacity(on ? 1 : 0)
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).scaleEffect(on ? 1 : 0.2).opacity(on ? 1 : 0)
                    }
                    .frame(width: 20, height: 20)
                    .animation(.spring(response: 0.32, dampingFraction: 0.62), value: on)
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            if let tune {
                Button(action: tune) { Image(systemName: "slider.horizontal.3").font(.system(size: 13)).foregroundStyle(Ink.quiet) }
                    .buttonStyle(RoundButton(size: 30)).accessibilityLabel(L("\(title) 的设置", "\(title) settings")).help(L("设置", "Settings"))
            } else { Color.clear.frame(width: 30, height: 30) }
        }
        .padding(.leading, Layout.inset).padding(.trailing, 12).frame(height: 58)
        .background(over ? Ink.text.opacity(0.025) : .clear)
        .onHover { over = $0 }.animation(.swift, value: over)
    }
}

private struct ServiceCard: View {
    let icon: String?
    var symbol = "plus"
    let title: String
    let detail: String
    let select: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 11) {
                Glyph(icon: icon, fallback: symbol, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.quiet).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13).frame(height: 60)
            .background(Ink.text.opacity(over ? 0.035 : 0), in: .rect(cornerRadius: Layout.groupRadius, style: .continuous))
            .background(Ink.group, in: .rect(cornerRadius: Layout.groupRadius, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(Press()).onHover { over = $0 }
        .animation(.spring(response: 0.26, dampingFraction: 0.8), value: over)
    }
}
