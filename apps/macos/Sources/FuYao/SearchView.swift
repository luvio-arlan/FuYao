import AppKit
import FuYaoKit
import SwiftUI

struct ConfirmSearch: View {
    let engine: TaskEngine
    let search: SearchDisclosure
    let id: TaskEngine.Consent.ID

    private var disclosure: String {
        guard let model = search.summarizer else {
            return L("只把这句话发给 \(search.host)。", "Only this query goes to \(search.host).")
        }
        if search.onDevice {
            return L("只把这句话发给 \(search.host)，由 \(model) 在这台 Mac 上总结。",
                     "Only this query goes to \(search.host). \(model) summarizes on this Mac.")
        }
        return L("只用这句话查 \(search.host)，总结时把查到的公开摘要发给 \(model)。",
                 "Only this query goes to \(search.host). For a summary, \(model) also receives the query and up to 5 public excerpts.")
    }

    @ViewBuilder private var actions: some View {
        Button(search.summarizer == nil ? L("搜索", "Search") : L("搜索并总结", "Search & summarize")) {
            engine.reply(.once, to: id)
        }.buttonStyle(PillButton(kind: .primary)).keyboardShortcut(.return, modifiers: .command)
        if search.summarizer != nil {
            Button(L("仅搜索", "Search only")) { engine.reply(.wordsOnly, to: id) }.buttonStyle(PillButton(kind: .soft))
        }
        Button(L("取消", "Cancel")) { engine.reply(.no, to: id) }.buttonStyle(PillButton())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "globe").foregroundStyle(Ink.quiet)
                    .accessibilityHidden(true)
                Text(L("用\(search.provider.title)搜索？", "Search with \(search.provider.title)?"))
                    .font(.fyLabel.weight(.medium)).foregroundStyle(Ink.quiet)
            }
            Text(verbatim: search.query).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Text(disclosure).font(.fyLabel).foregroundStyle(Ink.quiet)
                .lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { actions }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { actions }
            }.padding(.top, 3)
        }.padding(.vertical, 2)
    }
}

/// Inline references only navigate within this answer. A link is synthesized
/// from a checked index, never from a model-authored destination.
struct CitedAnswer: View {
    let summary: WebSummary
    let engine: TaskEngine

    var body: some View {
        Text(rich).font(.fyBody).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "fuyao-source", url.host() == "show",
                      let number = Int(url.lastPathComponent) else { return .discarded }
                let target = TaskEngine.SourceView.excerpt(number)
                engine.displaySources(engine.sourceView == target ? .collapsed : target)
                return .handled
            })
    }

    private var rich: AttributedString {
        var result = AttributedString()
        for part in summary.parts {
            var chunk = AttributedString(part.text)
            if let number = part.number {
                chunk.link = URL(string: "fuyao-source://show/\(number)")
                chunk.font = .system(size: 13, weight: .semibold)
                chunk.foregroundColor = Ink.accent
                if engine.sourceView == .excerpt(number) { chunk.backgroundColor = Ink.tint }
            }
            result += chunk
        }
        return result
    }
}

struct SearchSources: View {
    let engine: TaskEngine
    private var results: [WebResult] { engine.webResults }
    private var provider: SearchOptions.Provider? { engine.searchProvider }
    private var selected: Int? {
        if case .excerpt(let id) = engine.sourceView { return id }
        return nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if selected != nil {
                    Button { engine.displaySources(.list) } label: {
                        Label(L("全部来源", "All sources"), systemImage: "list.bullet")
                    }.buttonStyle(.plain).font(.fyLabel).foregroundStyle(Ink.quiet)
                } else {
                    Text(L("来源", "Sources")).font(.fyLabel)
                    Text("· \(results.count)").font(.fyLabel).monospacedDigit().foregroundStyle(Ink.quiet)
                }
                Spacer()
                if provider == .wikipedia {
                    Link("Wikipedia · CC BY-SA", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                        .font(.fyCaption)
                } else if let provider { Text(provider.title).font(.fyCaption).foregroundStyle(Ink.quiet) }
            }
            ForEach(results.indices.filter { selected == nil || selected == $0+1 }, id: \.self) { i in
                let hit = results[i]
                let open = selected == i+1
                HStack(alignment: .top, spacing: 9) {
                    Text("\(i+1)").font(.fyCaption.monospacedDigit()).foregroundStyle(Ink.accent)
                        .frame(width: 21, height: 21).background(Ink.tint, in: .rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 4) {
                        Button { NSWorkspace.shared.open(hit.url) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: hit.title).font(.fyLabel).lineLimit(open ? nil : 1)
                                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.accent)
                                Spacer(minLength: 2)
                                Text(hit.site).font(.fyCaption).foregroundStyle(Ink.quiet).lineLimit(1)
                            }.frame(minHeight: 20).contentShape(.rect)
                        }.buttonStyle(.plain).help(hit.url.absoluteString)
                        .accessibilityLabel(L("在浏览器打开第 \(i+1) 条来源，\(hit.title)，\(hit.site)", "Open source \(i+1) in browser, \(hit.title), \(hit.site)"))
                        if !hit.excerpt.isEmpty && (engine.answer == nil || open) {
                            Text(verbatim: hit.excerpt).font(.fyCaption).lineSpacing(2).foregroundStyle(Ink.quiet)
                                .fixedSize(horizontal: false, vertical: true).lineLimit(open ? nil : 2).textSelection(.enabled)
                        }
                    }
                    if !hit.excerpt.isEmpty {
                        Button {
                            engine.displaySources(open ? .list : .excerpt(i+1))
                        } label: {
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Ink.quiet).frame(width: 24, height: 22).contentShape(.rect)
                        }.buttonStyle(.plain)
                        .accessibilityLabel(open ? L("收起第 \(i+1) 条", "Collapse source \(i+1)") : L("展开第 \(i+1) 条", "Expand source \(i+1)"))
                    }
                }
                if selected == nil && i < results.count-1 { Ink.hair.frame(height: Layout.hairline).padding(.leading, 30) }
            }
            if provider == .wikipedia {
                Text(L("摘自维基百科贡献者，已节选。点标题查看原文及修订历史。", "Excerpts from Wikipedia contributors. Open each title for the article and revision history."))
                    .font(.system(size: 11.5)).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 10)
    }
}
