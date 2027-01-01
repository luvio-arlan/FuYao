import AppKit
import FuYaoKit
import SwiftUI

struct ModelDetail: View {
    let store: ModelStore
    @State var draft: ModelProfile
    let back: () -> Void
    @State private var key = ""
    @State private var found: [ModelStore.Choice] = []
    @State private var status = ""
    @State private var bad = false
    @State private var job: Task<Void, Never>?
    @State private var more = false
    @State private var account: String?
    @State private var enabled = false
    @State private var registrations: [(id: String, name: String)] = []
    @State private var askDisconnect = false

    private var custom: Bool { draft.id.hasPrefix("custom-") }
    private var isWorking: Bool { job != nil }
    private var isActive: Bool { store.activeId == draft.id }
    private var hasSession: Bool { draft.plan && account != nil }
    private var existing: ModelProfile? { store.list.first { $0.id == draft.id } }
    private var sameHost: Bool { draft.baseUrl == existing?.baseUrl }
    /// 名字下面只有一句：现在是什么状态，或者下一步做什么。
    private var line: String {
        if draft.plan {
            return hasSession ? (enabled ? draft.payment : L("已登录，还差一步授权", "Signed in. One more approval needed."))
                : L("用自己的订阅额度，不另外花钱", "Use your own plan at no extra cost")
        }
        if draft.added, !dirty { return draft.local ? L("已连接本机服务", "Connected to a local server") : L("已连接 · ", "Connected · ") + draft.payment }
        if draft.local { return L("先启动本机服务，再连接", "Start the local server, then connect") }
        if custom { return L("填好地址和密钥就能用", "Enter an address and key") }
        return L("填入密钥就能用，\(draft.payment)", "Add a key to start. \(draft.payment).")
    }
    private var dirty: Bool { !key.isEmpty || draft != existing }
    private var usable: Bool { !draft.plan || (hasSession && enabled) }

    var body: some View {
        DetailSheet(parent: L("模型", "Models"), icon: draft.id, title: custom ? L("自定义服务", "Custom endpoint") : draft.displayName, detail: line, back: back) {
            action
        } content: {
            if !status.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: bad ? "exclamationmark.circle.fill" : "info.circle").accessibilityHidden(true)
                    Text(status).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .font(.fyLabel).foregroundStyle(bad ? Ink.mark : Ink.quiet)
                .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background((bad ? Ink.mark : Ink.text).opacity(0.06), in: .rect(cornerRadius: 12, style: .continuous))
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
            if draft.plan { subscription.disabled(isWorking) } else { service.disabled(isWorking) }
            if usable { options.disabled(isWorking && found.isEmpty) }
            if !draft.plan, draft.added || !custom {
                HStack(spacing: 2) {
                    if !custom { Button(more ? L("收起高级设置", "Hide advanced") : L("高级设置", "Advanced")) { more.toggle() } }
                    if draft.added { Button(L("断开连接…", "Disconnect…")) { askDisconnect = true } }
                }.buttonStyle(PillButton(kind: .quiet)).padding(.leading, -10)
            }
        }
        .animation(.unfurl, value: status).animation(.unfurl, value: more)
        .onAppear {
            if draft.plan { account = store.account; enabled = store.planEnabled; registrations = store.registrations }
            // 已经接上的，打开就把可选的模型列出来，不用再点一次。
            if draft.added, usable { start(login: false, save: false, quiet: true) }
        }
        .onChange(of: draft.baseUrl) { _, _ in found = []; key = ""; status = "" }
        .onChange(of: draft.dialect) { _, _ in found = []; status = "" }
        .onDisappear { cancel(); key = "" }
        .confirmationDialog(draft.plan ? L("退出 ChatGPT？", "Sign out of ChatGPT?") : L("断开并删除已保存的密钥？", "Disconnect and remove the saved key?"),
                            isPresented: $askDisconnect) {
            Button(draft.plan ? L("退出登录", "Sign out") : L("断开连接", "Disconnect"), role: .destructive) {
                store.disconnect(draft.id)
                back()
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    /// 这一页只有一个主按钮，按当下最该做的事变。
    @ViewBuilder private var action: some View {
        if isWorking, !(draft.added && !dirty) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Button(L("取消", "Cancel"), action: cancel).buttonStyle(PillButton(kind: .soft))
            }
        } else if draft.plan, !hasSession {
            Button(L("登录 ChatGPT", "Sign in")) { start(login: true, save: false) }.buttonStyle(PillButton(kind: .primary))
        } else if draft.plan, !enabled {
            Button(L("去授权", "Approve")) { start(login: true, save: false, consent: true) }.buttonStyle(PillButton(kind: .primary))
        } else if draft.added, !dirty {
            if isActive { InUse() } else { Button(L("使用", "Use")) { store.use(draft.id) }.buttonStyle(PillButton(kind: .primary)) }
        } else {
            Button(draft.added ? L("保存", "Save") : L("连接", "Connect")) { start(login: false, save: true) }
                .buttonStyle(PillButton(kind: .primary)).keyboardShortcut(.return, modifiers: .command)
        }
    }

    @ViewBuilder private var subscription: some View {
        if hasSession {
            Block {
                Row(title: L("账号", "Account"), detail: account) {
                    DropMenu(title: L("账号操作", "Account options")) {
                        [MenuItem(id: "usage", title: L("查看用量", "View usage"), icon: "chart.bar") { NSWorkspace.shared.open(ModelProfile.planUsage) },
                         MenuItem(id: "again", title: L("重新登录", "Sign in again"), icon: "arrow.clockwise") { start(login: true, save: false) },
                         MenuItem(id: "out", title: L("退出登录…", "Sign out…"), icon: "rectangle.portrait.and.arrow.right", apart: true) { askDisconnect = true }]
                    } label: { _ in Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.quiet).contentShape(.circle) }
                    .buttonStyle(RoundButton(size: 32))
                }
            }
        } else {
            Block {
                Row(title: L("包含在订阅里", "Included in your plan"), detail: L("日常用 GPT 6.1 Terra，难题用 GPT 6.3 Astra", "GPT 6.1 Terra for daily work, GPT 6.3 Astra for hard tasks")) { EmptyView() }
                Row(title: L("在浏览器里登录", "Sign in with your browser"), detail: L("扶摇拿不到你的密码，随时可以退出", "FuYao never sees your password. Sign out any time.")) { EmptyView() }
            }
        }
        if !hasSession, !registrations.isEmpty {
            Block {
                Row(title: L("用登录过的账号", "Use an earlier account")) {
                    DropMenu(title: L("选择账号", "Choose account")) {
                        registrations.map { account in
                            MenuItem(id: account.id, title: account.name + " · " + account.id.suffix(4), icon: "person.crop.circle") {
                                start(login: true, save: false, registration: account.id)
                            }
                        } + [MenuItem(id: "", title: L("使用其他账号", "Use a different account"), icon: "plus", apart: true) { start(login: true, save: false, new: true) }]
                    } label: { open in
                        HStack(spacing: 7) { Text(L("选择", "Choose")); Chevron(open: open) }
                    }.buttonStyle(PillButton(kind: .soft)).fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var service: some View {
        if custom || more || !draft.local {
            Block(name: L("连接", "Connection")) {
                if custom {
                    Row(title: L("名称", "Name")) {
                        TextField(L("给它起个名字", "Give it a name"), text: $draft.name).textFieldStyle(Field()).frame(width: 300)
                    }
                }
                if custom || more {
                    Row(title: L("协议", "Protocol")) {
                        DropPick(L("协议", "Protocol"), ModelProfile.Dialect.allCases.map { ($0.title, $0) }, pick: $draft.dialect)
                    }
                    Row(title: L("地址", "Base URL")) {
                        TextField(draft.dialect == .messages ? "https://api.anthropic.com" : "https://example.com/v1", text: $draft.baseUrl)
                            .autocorrectionDisabled().textFieldStyle(Field()).frame(width: 300)
                    }
                }
                Row(title: L("密钥", "API key"), detail: L("只存在这台 Mac 的钥匙串里", "Stored in this Mac’s Keychain")) {
                    SecureField(sameHost && draft.added && store.hasKey(draft.id) ? L("已保存", "Saved") : draft.local ? L("可以不填", "Optional") : L("粘贴密钥", "Paste your key"), text: $key)
                        .textFieldStyle(Field()).frame(width: 300)
                        .onSubmit { if !key.isEmpty { start(login: false, save: true) } }
                }
                if !draft.local, sameHost, !draft.added, let u = draft.keyPage {
                    Row(title: L("还没有密钥？", "Need a key?")) {
                        Link(destination: u) { HStack(spacing: 5) { Text(L("去 \(draft.displayName) 获取", "Get one from \(draft.displayName)")); Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)) } }
                            .font(.fyLabel).foregroundStyle(Ink.accent)
                    }
                }
            }
        }
    }

    private var options: some View {
        Block(name: L("偏好", "Preferences")) {
            Row(title: L("模型", "Model"), detail: Self.note(draft.model) ?? (found.isEmpty && ModelName.pretty(draft.model) != draft.model ? draft.model : nil)) {
                if !found.isEmpty {
                    // Swift 6.3.3 在把方法引用直接转成 Binding 的隔离回调时会在 IRGen 崩溃。
                    DropPick(L("模型", "Model"), Array(zip(ModelStore.Choice.titles(ranked), ranked.map(\.id))),
                             pick: Binding(get: { draft.model }, set: { id in choose(id) }), note: Self.note)
                } else {
                    ModelField(id: $draft.model).disabled(draft.plan)
                }
            }
            if draft.dialect != .chat || custom || draft.effort != nil {
                Row(title: L("思考深度", "Reasoning"), detail: L("越深越稳，也越慢", "Deeper is steadier and slower")) {
                    Segments(title: L("思考深度", "Reasoning"), options: [
                        (L("自动", "Auto"), ""), (L("快", "Low"), "low"), (L("均衡", "Medium"), "medium"), (L("深", "High"), "high"),
                    ], pick: Binding { draft.effort ?? "" } set: { draft.effort = $0.isEmpty ? nil : $0; keep() })
                }
            }
            SwitchRow(title: L("看窗口画面", "See windows"), detail: L("第一次会先问你，可以随时在「隐私与数据」收回", "Asks the first time. Revoke it any time in Privacy & Data."),
                      value: Binding { draft.vision } set: { draft.vision = $0; keep() })
            if draft.vision, let sight = draft.sight {
                Row(title: L("看图精度", "Pointing accuracy"), detail: sight.advice) {
                    Text(sight.title).font(.system(size: 13)).foregroundStyle(Ink.quiet)
                }
            }
        }
    }

    private var ranked: [ModelStore.Choice] { found.filter { Self.note($0.id) != nil } + found.filter { Self.note($0.id) == nil } }

    private static func note(_ id: String) -> String? {
        switch id {
        case "gpt-6.1-terra": L("推荐，速度和能力均衡", "Recommended. Balanced speed and ability.")
        case "gpt-6.3-astra": L("难的任务用它，更费额度", "For hard tasks. Uses more of your plan.")
        case "deepseek-flash": L("便宜、快，适合日常", "Cheap and fast for everyday work")
        default: nil
        }
    }

    private func choose(_ id: String) {
        draft.model = id
        if id == "gpt-6.1-terra" { draft.effort = "low" } else if id == "gpt-6.3-astra" { draft.effort = "high" }
        keep()
    }

    /// 已经接上的服务，改偏好立刻生效，不用再找「保存」。
    private func keep() {
        guard let old = existing, old.added, key.isEmpty, old.baseUrl == draft.baseUrl, old.dialect == draft.dialect, old.name == draft.name else { return }
        store.put(draft)
        if let now = existing { draft = now }
    }

    private func cancel() {
        guard let running = job else { return }
        running.cancel()
        if draft.plan { store.cancelSignIn() }
        job = nil
        status = ""
    }

    private func start(login: Bool, save: Bool, registration: String? = nil, new: Bool = false, consent: Bool = false, quiet: Bool = false) {
        guard job == nil else { return }
        bad = false
        status = quiet ? "" : login ? L("在浏览器中完成登录，然后返回扶摇。", "Finish signing in in your browser.") : L("正在检查可用模型…", "Checking available models…")
        job = Task {
            defer { if !Task.isCancelled { job = nil } }
            do {
                if login {
                    account = try await store.signIn(registration: registration, new: new, consent: consent) { u in await MainActor.run { _ = NSWorkspace.shared.open(u) } }
                    try Task.checkCancellation()
                    NSApp.activate()
                    enabled = store.planEnabled
                    found = []
                    if !enabled { status = L("已登录。授权使用订阅后才能调用模型。", "Signed in. Approve plan usage before using a model."); return }
                }
                try await load(save: save, quiet: quiet)
            } catch {
                if !Task.isCancelled { (status, bad) = (error.localizedDescription, true) }
            }
        }
    }

    private func load(save: Bool, quiet: Bool = false) async throws {
        let trim = CharacterSet.whitespacesAndNewlines
        draft.name = draft.name.trimmingCharacters(in: trim)
        draft.model = draft.model.trimmingCharacters(in: trim)
        key = key.trimmingCharacters(in: trim)
        guard !draft.name.isEmpty || !save else {
            (status, bad) = (L("请填写服务名称。", "Enter a service name."), true)
            return
        }
        let options = try await store.choices(draft, key: key)
        try Task.checkCancellation()
        found = options
        guard !found.isEmpty else {
            (status, bad) = (L("没有可用的模型。请检查服务或账号。", "No models available. Check your provider or account."), true)
            return
        }
        if !found.contains(where: { $0.id == draft.model }) {
            if draft.plan || (draft.local && draft.model.isEmpty) {
                draft.model = (draft.plan ? found.first(where: { $0.id == "gpt-6.1-terra" }) : nil)?.id ?? found[0].id
                if draft.plan, !draft.model.contains("terra") { draft.effort = nil }
                (status, bad) = (L("已选中可用模型。请核对后再保存。", "Review the available model before saving."), false)
            } else {
                (status, bad) = (L("请从可用清单中选择模型。", "Choose a model from the list."), !draft.model.isEmpty)
            }
            return
        }
        if !save {
            status = ""
            return
        }
        if !key.isEmpty && !store.setKey(draft.id, key) {
            (status, bad) = (L("无法将密钥存入钥匙串。", "Could not save the key to Keychain."), true)
            return
        }
        key = ""
        draft.added = true
        store.put(draft)
        if let now = existing { draft = now }
        store.use(draft.id)
        status = ""
    }
}

/// 平时写的是人看的名字，点一下才露出接口里的代号来改。
private struct ModelField: View {
    @Binding var id: String
    @State private var editing = false
    @State private var over = false
    @FocusState private var focused: Bool

    var body: some View {
        if editing || id.isEmpty {
            TextField(L("模型代号", "Model ID"), text: $id)
                .autocorrectionDisabled().textFieldStyle(Field()).focused($focused).frame(width: 300)
                .accessibilityLabel(L("模型代号", "Model ID"))
                .onAppear { if editing { focused = true } }
                .onSubmit { editing = false }
                .onChange(of: focused) { _, on in editing = on }
        } else {
            Button { editing = true } label: {
                HStack(spacing: 7) {
                    Text(ModelName.pretty(id)).font(.system(size: 13)).lineLimit(1)
                    Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(Ink.quiet).opacity(over ? 1 : 0.6)
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(Ink.text.opacity(over ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect).padding(.trailing, -8)
            }
            .buttonStyle(.plain).onHover { over = $0 }.animation(.swift, value: over)
            .accessibilityLabel(L("模型，\(ModelName.pretty(id))，点按修改代号", "Model, \(ModelName.pretty(id)). Press to edit its ID."))
        }
    }
}
