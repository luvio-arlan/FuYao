import Foundation

/// These commands only traverse the current result list. Page contents,
/// answer text and source titles are never parsed as follow-up instructions.
enum WebFollowUp: Equatable {
    case show(Int), read(Int), next(Int), list, hide

    init?(_ raw: String) {
        guard raw.utf8.count <= 120 else { return nil }
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn:"。.!！")))
            .split(whereSeparator: \.isWhitespace).joined(separator:" ")
        switch text {
        case "显示来源","查看来源","所有来源","展开来源","show sources","list sources","show all sources": self = .list
        case "收起来源","隐藏来源","返回回答","回到回答","back to answer","hide sources","close sources": self = .hide
        case "下一条来源","下一个来源","下一篇来源","next source": self = .next(1)
        case "上一条来源","上一个来源","上一篇来源","previous source": self = .next(-1)
        default:
            let names = [("一","one","first"),("二","two","second"),("三","three","third"),
                         ("四","four","fourth"),("五","five","fifth")]
            for (index, words) in names.enumerated() {
                let n = index + 1
                let targets = ["source \(n)","source \(words.1)", "the \(words.2) source",
                               "第\(n)条来源", "第\(words.0)条来源","第\(n)个来源","第\(words.0)个来源",
                               "来源\(n)", "来源\(words.0)"]
                for target in targets where text.hasSuffix(target) {
                    switch text.dropLast(target.count).trimmingCharacters(in:.whitespaces) {
                    case "","show","view","看","查看","显示","展开": self = .show(n); return
                    case "read","read out","read me","朗读","读一下","读出","念一下","读","念": self = .read(n); return
                    default: break
                    }
                }
            }
            return nil
        }
    }
}

extension TaskEngine {
    public enum SourceView: Equatable, Sendable {
        case collapsed, list, excerpt(Int)
    }

    /// An inline citation expands the matching excerpt locally. Opening a
    /// site is a separate action on its title, with the real host visible.
    public func displaySources(_ state: SourceView) {
        guard interaction == .web, !webResults.isEmpty else { return }
        if case .excerpt(let number) = state, !(1...webResults.count).contains(number) { return }
        sourceView = state
    }

    func answerFromSearch(_ text: String, spoken: Bool) -> Bool {
        guard interaction == .web, !webResults.isEmpty, !busy, confirmation == nil,
              consent == nil, question == nil, let intent = WebFollowUp(text) else { return false }
        let selected: Int, explicit: Bool
        switch intent {
        case .list: displaySources(.list); return true
        case .hide: displaySources(.collapsed); return true
        case .show(let index): selected = index; explicit = false
        case .read(let index): selected = index; explicit = true
        case .next(let direction):
            if case .excerpt(let current) = sourceView { selected = current + direction }
            else { selected = direction > 0 ? 1 : webResults.count }
            explicit = spoken
        }
        guard (1...webResults.count).contains(selected) else {
            let count = webResults.count
            let note = L("共有 \(count) 条来源。", "There \(count == 1 ? "is one source" : "are \(count) sources").")
            notice = Notice(text: note)
            if spoken, micLive { voice.say(note) }
            return true
        }
        displaySources(.excerpt(selected))
        if notice?.kind == .info { notice = nil }
        if explicit && (!spoken || micLive) {
            let source = webResults[selected-1]
            let title = L("来源 \(selected)，\(source.title)。", "Source \(selected). \(source.title).")
            voice.say(title + " " + source.excerpt, requested: true)
        }
        return true
    }
}
