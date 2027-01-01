import FuYaoKit
import SwiftUI

struct SearchPage: View {
    @Bindable var prefs: Prefs
    @State private var address = ""
    @State private var token = ""
    @State private var saved = false
    @State private var warning: String?
    @State private var remove = false

    var body: some View {
        Sheet(title: L("联网搜索", "Web Search")) {
            Block {
                Row(title: L("搜索来源", "Search provider"), detail: detail) {
                    DropPick(L("搜索来源", "Search provider"), SearchOptions.Provider.allCases.map { ($0.title, $0) }, pick: $prefs.search.provider)
                }
                if prefs.search.provider == .brave {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            SecureField(saved ? L("已存入钥匙串，输入新密钥可替换", "Saved in Keychain. Enter a key to replace it.") : "Brave Search API key", text: $token)
                                .textFieldStyle(Field()).onSubmit { saveKey() }
                            Button(L("保存", "Save"), action: saveKey).buttonStyle(PillButton(kind: .soft)).disabled(token.isEmpty)
                        }
                        HStack {
                            Link(L("获取密钥和查看价格", "Get a key and check pricing"), destination: URL(string: "https://api-dashboard.search.brave.com/")!)
                            Spacer()
                            if saved { Button(L("移除密钥", "Remove key")) { remove = true }.buttonStyle(.plain).foregroundStyle(Ink.danger) }
                        }.font(.fyCaption)
                    }.padding(.horizontal, Layout.inset).padding(.vertical, 14)
                        .confirmationDialog(L("移除保存的搜索密钥？", "Remove the saved search key?"), isPresented: $remove) {
                            Button(L("移除", "Remove"), role: .destructive) { if SearchOptions.saveKey("") { saved = false } }
                        }
                }
                if prefs.search.provider == .searxng {
                    HStack {
                        TextField(L("服务地址", "Service URL"), text: $address).textFieldStyle(Field()).onSubmit { saveEndpoint() }
                        Button(L("保存", "Save"), action: saveEndpoint).buttonStyle(PillButton(kind: .soft)).disabled(address == prefs.search.searxng)
                    }.padding(.horizontal, Layout.inset).padding(.vertical, 14)
                }
                SwitchRow(title: L("整理成答案", "Summarize results"),
                          detail: L("搜完由模型归纳成一段，并标出来源", "A model sums up the results and cites its sources"), value: $prefs.search.summarize)
            }
            if let warning { Text(warning).font(.fyLabel).foregroundStyle(Ink.danger) }
            Note(L("说「联网搜索无障碍设计」就会搜。发出去的只有你确认过的关键词，不带窗口、附件和之前的对话。",
                   "Say “Search the web for accessible design”. Only the keywords you approve are sent, never windows, files or chat history."))
        }
        .onAppear { address = prefs.search.searxng; if prefs.search.provider == .brave { saved = SearchOptions.hasKey } }
        .onChange(of: prefs.search.provider) { _, p in
            if p == .brave { saved = SearchOptions.hasKey }
            token = ""
            warning = nil
        }
    }

    private var detail: String {
        switch prefs.search.provider {
        case .wikipedia: L("百科条目和背景知识，无需密钥", "Encyclopedia articles and background. No key needed.")
        case .brave: L("通用网页搜索，按 Brave 的方案计费", "General web results. Brave plan rates apply.")
        case .searxng: L("连接已启用 JSON 的自托管实例。仅本机允许 HTTP。", "Connect your own JSON-enabled instance. HTTP is limited to loopback.")
        }
    }

    private func saveEndpoint() {
        var next = prefs.search
        next.searxng = address.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try next.validate(); prefs.search = next; warning = nil; address = next.searxng }
        catch { warning = error.localizedDescription }
    }

    private func saveKey() {
        let key = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard SearchOptions.saveKey(key) else { warning = L("未能写入钥匙串。", "Couldn’t save to Keychain."); return }
        token = ""
        saved = true
        warning = nil
    }
}
