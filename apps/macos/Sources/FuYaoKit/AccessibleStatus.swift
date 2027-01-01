import Foundation

extension TaskEngine {
    public struct AccessibleStatus: Equatable, Sendable {
        public let text: String
        let turn: Int
        let prompt: String?
    }

    /// Announce a decision or a settled result once. Neither token updates
    /// nor meter ticks should interrupt VoiceOver or feed live dictation.
    public var accessibleStatus: AccessibleStatus? {
        guard !micActive, !hearing, !speaking else { return nil }
        func status(_ message: String, prompt: String? = nil) -> AccessibleStatus? {
            let brief = message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !brief.isEmpty else { return nil }
            return AccessibleStatus(text: String(brief.prefix(180)), turn: turn, prompt: prompt)
        }
        if let c = confirmation {
            return status(L("请确认。\(c.title)", "Confirmation needed. \(c.title)"), prompt: c.id.uuidString)
        }
        if let c = consent {
            return status(L("请检查即将发给 \(c.host) 的内容。", "Review what will be shared with \(c.host)."), prompt: c.id.uuidString)
        }
        if let q = question {
            if q.localCheck {
                return status(q.text + L(" 可确认或取消。", " Confirm or cancel."), prompt: q.id.uuidString)
            }
            let options = q.options.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "  ")
            let next = q.page + 1 < q.pages ? L("  还有下一页。", "  More on the next page.") : ""
            return status(q.text + "  " + options + next, prompt: q.id.uuidString)
        }
        guard !busy else { return nil }
        if !numbers.isEmpty {
            let n = numbers.count
            return status(L("已标出 \(n) 项。可以通过辅助功能操作选择，或说“读出编号”。",
                            "\(n) controls numbered. Choose an accessibility action or say “read numbers”."))
        }
        if let r = remark { return status(r.text) }
        if !webResults.isEmpty { return status(L("已找到 \(webResults.count) 个来源。", "\(webResults.count) sources found.")) }
        return nil
    }
}
