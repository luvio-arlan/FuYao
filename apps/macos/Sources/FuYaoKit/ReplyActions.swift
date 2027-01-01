import Foundation

/// Speech boundaries double as restart points. Keep every character,
/// including decimals, combining marks, and punctuation inside quotations.
struct ReadingCursor {
    let turn: Int
    let source: String
    let parts: [String]
    var next = 0

    init(turn: Int, text: String, narration: String? = nil) {
        self.turn = turn
        source = text
        let text = narration ?? text
        var groups = [String]()
        var start = text.startIndex, i = start, breakAt: String.Index?
        var count = 0
        while i < text.endIndex {
            let c = text[i]
            let after = text.index(after: i)
            count += 1
            if c.isWhitespace || "，,、；;".contains(c) { breakAt = after }
            let period = c == "." && (after == text.endIndex || text[after].isWhitespace)
            let sentence = period || c.isNewline || "。！？!?".contains(c)
            if sentence || count >= 220 || after == text.endIndex {
                var end = after
                if !sentence, after != text.endIndex, let split = breakAt,
                   text.distance(from: start, to: split) > 80 { end = split }
                // Attach closing punctuation to the preceding sentence.
                while end < text.endIndex, "”’」』）)]。！？!?".contains(text[end]) { text.formIndex(after: &end) }
                let section = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                if !section.isEmpty { groups.append(section) }
                start = end
                i = end
                count = 0
                breakAt = nil
            } else {
                i = after
            }
        }
        parts = groups
    }
}

extension Guide {
    var controlsReply: Bool {
        switch self {
        case .readAnswer, .continueReading, .copyAnswer: true
        default: false
        }
    }
}

extension TaskEngine {
    /// Only a settled answer can reach the clipboard. The platform adapter
    /// performs the copy and reports success. This never becomes a model tool.
    @discardableResult
    public func copyAnswer() -> Bool {
        guard !busy, question == nil, consent == nil, confirmation == nil,
              let answer, answer.outcome != .saying, !answer.text.isEmpty else { return false }
        let copied: String
        if let summary = answer.webSummary {
            guard let cited = summary.copyText(results: webResults) else { return false }
            copied = cited
        } else { copied = answer.text }
        guard onCopyAnswer(copied) else { return false }
        copyAcknowledgement = .now
        return true
    }

    func handleReply(_ action: Guide, spoken: Bool) {
        guard !busy, confirmation == nil, consent == nil, question == nil else { return }
        func hint(_ message: String) {
            notice = Notice(text: message)
            if spoken && micLive { voice.say(message) }
        }
        guard let answer, answer.outcome != .saying,
              !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return hint(L("还没有可以朗读或复制的回答。", "There’s no answer to read or copy yet."))
        }
        if action == .copyAnswer {
            guard copyAnswer() else { return hint(L("没能复制回答。", "Couldn’t copy the answer.")) }
            if spoken && micLive { voice.say(L("已复制。", "Copied.")) }
            return
        }
        if action == .readAnswer || reading?.turn != turn || reading?.source != answer.text {
            reading = ReadingCursor(turn: turn, text: answer.text, narration: answer.webSummary?.narration)
        }
        guard let reading, reading.next < reading.parts.count else {
            return hint(L("已经读完。说“从头读”可以再听一遍。", "End of the answer. Say “read from the start” to hear it again."))
        }
        if notice?.kind == .info { notice = nil }
        narrate()
    }

    private func narrate() {
        guard let cursor = reading, cursor.turn == turn, answer?.text == cursor.source,
              cursor.parts.indices.contains(cursor.next) else { return }
        let n = cursor.next, owner = cursor.turn
        voice.read(cursor.parts[n]) { [weak self] in
            guard let self, self.turn == owner, self.reading?.next == n else { return }
            self.reading?.next += 1
            self.narrate()
        }
    }
}
