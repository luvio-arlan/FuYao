import Foundation
import Observation

/// 一个可以用的模型：说哪种协议、在哪、叫什么。密钥不在这里，在钥匙串里。
public struct ModelProfile: Codable, Identifiable, Equatable, Sendable {
    public enum Dialect: String, Codable, Sendable, CaseIterable {
        case messages, responses, chat
        public var title: String {
            switch self {
            case .messages: "Anthropic Messages"
            case .responses: "OpenAI Responses"
            case .chat: "Chat Completions"
            }
        }
    }

    public var id: String
    public var name: String
    public var dialect: Dialect
    public var baseUrl: String
    public var model: String
    public var vision: Bool
    public var effort: String?
    /// 不用密钥，用自己的 ChatGPT 账号登录，花订阅里的额度。
    public var plan: Bool { id == ChatGPT.id }
    /// 用户选过「以后都允许」：发给它之前不再逐次询问。
    public fileprivate(set) var trusted = false
    /// 用户选过「以后都可以看」：看不清时直接把窗口画面发给它，不再一张一张问。
    public fileprivate(set) var watches: Bool?
    /// 量过一次的眼力。换了模型就作废。
    public fileprivate(set) var sight: Eyesight?
    /// 用户实际接上了它。
    public var added = false

    public init(id: String, name: String, dialect: Dialect, baseUrl: String, model: String, vision: Bool, effort: String? = nil, added: Bool = false) {
        (self.id, self.name, self.dialect, self.baseUrl) = (id, name, dialect, baseUrl)
        (self.model, self.vision, self.effort, self.added) = (model, vision, effort, added)
    }

    public static let native = ModelProfile(id: "fuyao.qwen35.4b", name: "Qwen 3.5 4B", dialect: .chat,
        baseUrl: "fuyao://localhost/on-device", model: LocalWeights.modelID, vision: false)
    public var onDevice: Bool { id == Self.native.id }

    public var host: String { URL(string: baseUrl)?.host() ?? baseUrl }
    static func isLocal(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) }
    public var local: Bool { Self.isLocal(host) }

    func validate() throws {
        if onDevice {
            guard baseUrl == Self.native.baseUrl, model == LocalWeights.modelID,
                  dialect == .chat, !vision, effort == nil else { throw LocalIssue.invalid }
            return
        }
        guard let url = URL(string: baseUrl), url.query == nil, !baseUrl.contains("\\"),
              !baseUrl.contains(where: \.isWhitespace), baseUrl.utf8.count <= 2_048,
              !baseUrl.contains("%"), !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
              url.port.map({ (1...65535).contains($0) }) ?? true,
              !plan || (baseUrl == ChatGPT.resource && dialect == .responses) else {
            throw Brain.Refusal(text: L("服务地址无效。请检查协议、主机名和路径。", "Check the scheme, host, port, and path of the service URL."))
        }
        try Link.check(url)
    }
    /// 展示用的模型名，不带来源前缀。
    /// 界面上用的模型名。发请求用的是 `model`，两不相干。
    public var short: String { ModelName.pretty(onDevice ? Self.native.name : model) }

    var wire: [String: Any] {
        var d: [String: Any] = ["id": id, "dialect": dialect.rawValue, "baseUrl": baseUrl, "model": model, "vision": vision, "plan": plan]
        d["effort"] = effort
        return d
    }

    /// Display labels follow the UI language. User-defined names are never translated.
    public var displayName: String {
        guard AppLanguage.usesEnglish else { return name }
        return ["doubao": "Doubao", "qwen": "Qwen", "glm": "GLM", "siliconflow": "SiliconFlow"][id] ?? name
    }

    public var payment: String {
        if onDevice { return L("在这台 Mac 上运行", "Runs on this Mac") }
        if plan { return L("使用 ChatGPT 订阅额度", "Using ChatGPT plan") }
        if local { return L("本机服务", "Local endpoint") }
        return L("按服务商定价计费", "Billed by provider")
    }

    public static let planUsage = URL(string: "https://chatgpt.com/settings/usage")!

    /// 一句话说清楚是谁家的。
    public var maker: String {
        if AppLanguage.usesEnglish {
            if plan { return "ChatGPT plan" }
            if local { return "Local service" }
            return host
        }
        return switch id {
        case "anthropic": "Anthropic"
        case ChatGPT.id: "用你的订阅额度"
        case "openai": "OpenAI 开放平台"
        case "qwen": "阿里云百炼"
        case "deepseek": "深度求索"
        case "kimi": "月之暗面"
        case "glm": "智谱开放平台"
        case "gemini": "Google"
        case "doubao": "火山方舟"
        case "minimax": "MiniMax 开放平台"
        case "siliconflow": "很多家开源模型"
        case "openrouter": "一把密钥，很多家"
        default: local ? "在这台 Mac 上运行" : host
        }
    }

    /// 去哪里拿密钥。
    public var keyPage: URL? {
        let s: String? = switch id {
        case "anthropic": "https://platform.claude.com/settings/keys"
        case "openai": "https://platform.openai.com/api-keys"
        case "qwen": "https://bailian.console.aliyun.com"
        case "deepseek": "https://platform.deepseek.com/api_keys"
        case "kimi": "https://platform.moonshot.cn/console/api-keys"
        case "glm": "https://open.bigmodel.cn"
        case "gemini": "https://aistudio.google.com/apikey"
        case "doubao": "https://console.volcengine.com/ark"
        case "minimax": "https://platform.minimaxi.com"
        case "siliconflow": "https://cloud.siliconflow.cn"
        case "openrouter": "https://openrouter.ai/keys"
        default: nil
        }
        return s.flatMap { URL(string: $0) }
    }

    /// 出厂清单。模型名只是起点，设置里会向厂商要实时列表。
    public static let presets: [ModelProfile] = [
        .init(id: ChatGPT.id, name: "ChatGPT", dialect: .responses, baseUrl: ChatGPT.resource, model: "gpt-6.1-terra", vision: true, effort: "low"),
        .init(id: "anthropic", name: "Claude", dialect: .messages, baseUrl: "https://api.anthropic.com", model: "claude-opus-5-6", vision: true, effort: "low"),
        .init(id: "openai", name: "OpenAI", dialect: .responses, baseUrl: "https://api.openai.com/v1", model: "gpt-6.1-terra", vision: true, effort: "low"),
        .init(id: "qwen", name: "通义千问", dialect: .chat, baseUrl: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max", vision: true),
        .init(id: "deepseek", name: "DeepSeek", dialect: .chat, baseUrl: "https://api.deepseek.com", model: "deepseek-flash", vision: true),
        .init(id: "kimi", name: "Kimi", dialect: .chat, baseUrl: "https://api.moonshot.cn/v1", model: "kimi-k3.1-pro", vision: true),
        .init(id: "glm", name: "智谱 GLM", dialect: .chat, baseUrl: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4", vision: false),
        .init(id: "gemini", name: "Gemini", dialect: .chat, baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-3.8-flash", vision: true),
        // 这几家的模型名变得快，不预填，接通后从实时清单里选。
        .init(id: "doubao", name: "豆包", dialect: .chat, baseUrl: "https://ark.cn-beijing.volces.com/api/v3", model: "", vision: false),
        .init(id: "minimax", name: "MiniMax", dialect: .chat, baseUrl: "https://api.minimaxi.com/v1", model: "", vision: false),
        .init(id: "siliconflow", name: "硅基流动", dialect: .chat, baseUrl: "https://api.siliconflow.cn/v1", model: "", vision: false),
        .init(id: "openrouter", name: "OpenRouter", dialect: .chat, baseUrl: "https://openrouter.ai/api/v1", model: "", vision: false),
        .init(id: "ollama", name: "Ollama", dialect: .chat, baseUrl: "http://localhost:11434/v1", model: "", vision: false),
        .init(id: "lmstudio", name: "LM Studio", dialect: .chat, baseUrl: "http://localhost:1234/v1", model: "", vision: false),
    ]
}

@MainActor
@Observable
public final class ModelStore {
    private struct File: Codable { var active: String?; var mask: Bool; var list: [ModelProfile] }

    @ObservationIgnored var runner: LocalRunner?
    public internal(set) var onDevicePack: OnDevicePack?
    public private(set) var list = ModelProfile.presets
    public private(set) var activeId: String?
    /// 外发前把手机号、证件号、邮箱、密钥换成代号。
    public var mask = true { didSet { if oldValue != mask { save(); invalidate() } } }
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private(set) var session = UUID()
    @ObservationIgnored private var signingIn = false
    private let url: URL?

    public var active: ModelProfile? { list.first { $0.id == activeId && $0.added && !$0.model.isEmpty } }
    public var ready: [ModelProfile] { list.filter { $0.added && !$0.model.isEmpty } }

    public init(support: URL?) {
        url = support?.appending(path: "models.json")
        if let support, let helper = Bundle.main.url(forAuxiliaryExecutable: "FuYaoLocal") {
            let weights = LocalWeights.qwen(in: support.appending(path: "Models"))
            runner = LocalRunner(executable: helper, weights: weights)
            onDevicePack = OnDevicePack(weights: weights)
        }
        defer {
            // A slim build can open a profile saved with the optional runner.
            // Never replace a missing on-device model with a hosted provider.
            list.removeAll(where: \.onDevice)
            if onDevicePack?.installed == true {
                var local = ModelProfile.native
                local.added = true
                list.append(local)
            } else if activeId == ModelProfile.native.id { activeId = nil }
            // 旧版本更换密钥时可能只撤销文字许可。
            for i in list.indices where !list[i].trusted || !list[i].vision || !list[i].added {
                list[i].watches = nil
            }
        }
        guard let url, let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d) else { return }
        // 用户接上的照旧；没接过的跟着新版本走，多出来的厂商补上。
        list = ModelProfile.presets.map { p in f.list.first { $0.id == p.id && $0.added } ?? p } + f.list.filter { x in !ModelProfile.presets.contains { $0.id == x.id } }
        (activeId, mask) = (f.active, f.mask)
    }

    @discardableResult private func save() -> Bool {
        guard let url else { return true }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(File(active: activeId, mask: mask, list: list)).write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    private func invalidate() {
        session = UUID()
        onChange()
    }

    public func use(_ id: String) {
        guard activeId != id, ready.contains(where: { $0.id == id }) else { return }
        activeId = id
        save()
        invalidate()
    }

    public func goOffline() {
        guard activeId != nil else { return }
        activeId = nil
        save()
        invalidate()
    }

    public func put(_ proposed: ModelProfile) {
        let old = active
        // 编辑器只能写配置。授权与校准结果只从当前记录继承，不能从旧窗口带回。
        var p = proposed
        (p.trusted, p.watches, p.sight) = (false, nil, nil)
        if let i = list.firstIndex(where: { $0.id == p.id }) {
            let saved = list[i]
            if saved.added, p.added, saved.baseUrl == p.baseUrl, saved.model == p.model, saved.dialect == p.dialect {
                p.trusted = saved.trusted
                if p.vision {
                    p.sight = saved.sight
                    if p.trusted { p.watches = saved.watches }
                }
            }
            list[i] = p
        } else { list.append(p) }
        if p.added, active == nil { activeId = p.id }
        save()
        if old != active { invalidate() }
    }

    func rememberConsent(_ id: String, image: Bool, session: UUID) {
        guard session == self.session, active?.id == id, id != ChatGPT.id || !signingIn,
              let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].trusted = true
        if image, list[i].vision { list[i].watches = true }
        save()
    }

    @discardableResult public func revoke(_ id: String) -> Bool {
        guard let i = list.firstIndex(where: { $0.id == id }), list[i].trusted || list[i].watches == true else { return true }
        list[i].trusted = false
        list[i].watches = nil
        if activeId == id { invalidate() }
        return save()
    }

    // 先在磁盘撤销旧权限，再允许钥匙串改写。写盘失败就保留原凭据。
    func prepareCredentialChange(_ id: String) -> Bool {
        guard let i = list.firstIndex(where: { $0.id == id && $0.added }) else { return true }
        list[i].trusted = false
        list[i].watches = nil
        list[i].sight = nil
        if activeId == id { invalidate() }
        return save()
    }

    func measured(_ session: UUID, _ sight: Eyesight) {
        guard self.session == session, let p = active, p.vision,
              let i = list.firstIndex(where: { $0.id == p.id }) else { return }
        list[i].sight = sight
        save()
    }

    /// 断开：密钥一并从钥匙串里删掉。
    public private(set) var signOutNotice: String?
    public func dismissSignOutNotice() { signOutNotice = nil }
    public func disconnect(_ id: String) {
        if id == ChatGPT.id {
            Task {
                let revoked = await ChatGPT.shared.signOut()
                if !revoked {
                    signOutNotice = ChatGPT.account == nil ?
                        L("已在本机退出。远程撤销未确认，请在 ChatGPT 中检查授权。", "Signed out locally. Check access in ChatGPT, as remote revocation wasn’t confirmed.") :
                        L("无法从钥匙串清除账号，请重新尝试。", "Could not remove the account from Keychain. Please retry.")
                }
            }
        } else if id != ModelProfile.native.id, !Vault.write(id, "") {
            signOutNotice = L("无法从钥匙串清除密钥，请重新尝试。", "Could not remove the key from Keychain. Please retry.")
            return
        }
        if let i = list.firstIndex(where: { $0.id == id }) {
            if let p = ModelProfile.presets.first(where: { $0.id == id }) { list[i] = p } else { list.remove(at: i) }
        }
        if activeId == id { goOffline() } else { save() }
    }

    public func setKey(_ id: String, _ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, id != ChatGPT.id, id != ModelProfile.native.id, Self.validKey(key) else { return false }
        return prepareCredentialChange(id) && Vault.write(id, key)
    }
    nonisolated static func validKey(_ text: String) -> Bool {
        text.utf8.count < 16_384 && text.utf8.allSatisfy { (33...126).contains($0) }
    }
    public func hasKey(_ id: String) -> Bool { Vault.has(id) }

    /// 登录着的 ChatGPT 账号。
    public var account: String? { ChatGPT.account }
    public var planEnabled: Bool { ChatGPT.enabled }
    public var registrations: [(id: String, name: String)] { ChatGPT.registrations.map { ($0.id, $0.email) } }
    public func signIn(registration: String? = nil, new: Bool = false, consent: Bool = false,
                       open: @escaping @Sendable (URL) async -> Void) async throws -> String {
        guard !signingIn else { throw CancellationError() }
        guard prepareCredentialChange(ChatGPT.id) else { throw ChatGPT.noKeychain }
        signingIn = true
        defer {
            signingIn = false
            if activeId == ChatGPT.id { invalidate() }
        }
        return try await ChatGPT.shared.signIn(registration: registration, new: new, consent: consent, open: open)
    }
    public func cancelSignIn() { Task { await ChatGPT.shared.cancel() } }

    /// 发请求要带的凭据，用的那一刻才取。
    func credential(_ p: ModelProfile, force: Bool = false) async throws -> String {
        try p.validate()
        if p.onDevice { return "" }
        if p.plan {
            guard !signingIn else { throw CancellationError() }
            return try await ChatGPT.shared.access(force: force)
        }
        guard let original = list.first(where: { $0.id == p.id }) else { return "" }
        guard p.baseUrl == original.baseUrl else {
            if original.added, !original.local { throw Brain.Refusal(text: L("服务地址变了。请为新地址重新填写密钥。", "Enter a new key for the changed service address.")) }
            return ""
        }
        return original.added ? Vault.read(p.id) ?? "" : ""
    }

    public struct Choice: Hashable, Identifiable, Sendable {
        public let id: String
        public let name: String
    }

    /// Discovery sends no task content. Keep an account's server order, while API
    /// catalogs are sorted so switching across compatible providers is predictable.
    public func choices(_ p: ModelProfile, key typed: String = "") async throws -> [Choice] {
        try p.validate()
        if p.onDevice { throw LocalIssue.invalid }
        let base = p.baseUrl.trimmingCharacters(in: .init(charactersIn: "/ "))
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validKey(typed), !p.plan || typed.isEmpty else {
            throw Brain.Refusal(text: L("请检查密钥格式。", "Check the key format."))
        }
        let key = typed.isEmpty ? try await credential(p) : typed
        if p.host == "openrouter.ai" { _ = try await ask(base + "/key", p, key) }
        let data = try await ask(base + (p.dialect == .messages ? "/v1/models?limit=100" : "/models"), p, key)
        guard let l = Self.catalog(in: data, plan: p.plan) else {
            throw Brain.Refusal(text: L("没有读到模型清单。请检查服务地址和协议。", "No model catalog found. Check the service URL and protocol."))
        }
        return l
    }

    public func fetchModels(_ p: ModelProfile, key typed: String = "") async throws -> [String] {
        try await choices(p, key: typed).map(\.id)
    }

    nonisolated static func catalog(in data: Data, plan: Bool) -> [Choice]? {
        struct M: Decodable {
            let id: String?
            let slug: String?
            let visibility: String?
            let name: String?
            let display_name: String?
        }
        struct List: Decodable { let data: [M]?; let models: [M]? }
        guard data.count <= 8_388_608, let l = try? JSONDecoder().decode(List.self, from: data),
              let all = plan ? l.models : (l.models ?? l.data) else { return nil }
        var seen: Set<String> = []
        var results: [Choice] = []
        func safe(_ s: String) -> Bool {
            !s.isEmpty && s.utf8.count <= 256 && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
        for row in all.prefix(20_000) {
            guard plan ? row.visibility == "list" : (row.visibility == nil || row.visibility == "list"),
                  var id = plan ? row.slug : (row.slug ?? row.id ?? row.name) else { continue }
            if !plan && id.hasPrefix("models/") { id.removeFirst(7) }
            guard safe(id), !id.contains(where: \.isWhitespace), seen.insert(id).inserted else { continue }
            results.append(Choice(id: id, name: row.display_name.flatMap { safe($0) ? $0 : nil } ?? id))
        }
        return plan ? results : results.sorted { $0.id < $1.id }
    }

    nonisolated static func names(in data: Data) -> [String]? {
        catalog(in: data, plan: false)?.map(\.id)
    }

    private func ask(_ address: String, _ p: ModelProfile, _ key: String) async throws -> Data {
        guard let url = URL(string: address) else { throw Brain.Refusal(text: L("地址不对", "Invalid address")) }
        try Link.check(url)
        var r = URLRequest(url: url, timeoutInterval: 12)
        if !key.isEmpty {
            if p.dialect == .messages { r.setValue(key, forHTTPHeaderField: "x-api-key") } else { r.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        }
        if p.dialect == .messages { r.setValue(p.host == "api.anthropic.com" ? "2026-10-21" : "2023-06-01", forHTTPHeaderField: "anthropic-version") }
        let data: Data, code: Int
        do { (data, code) = try await Link.limited(r, maximum: 8_388_608) } catch { throw Brain.Refusal(text: Link.say(error, p)) }
        guard code == 200 else {
            if p.plan, code == 401 || code == 403 {
                throw Brain.Refusal(text: L("请检查 ChatGPT 订阅权限或重新登录。", "Check ChatGPT plan access or sign in again."))
            }
            throw Brain.Refusal(text: code == 401 || code == 403 ? L("请检查密钥和访问权限。", "Check the API key and access permissions.") : L("服务返回 \(code)，没有拿到模型清单。", "Could not load models (HTTP \(code))."))
        }
        return data
    }
}
