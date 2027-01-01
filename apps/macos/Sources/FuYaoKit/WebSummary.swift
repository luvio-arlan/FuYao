import Foundation

/// A citation is a reference into this one search response. A model never
/// supplies a destination. This checks the references, not the truth of a claim.
public struct WebSummary: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public let text: String
        public let number: Int?
    }

    public let parts: [Part]
    public var text: String { parts.map(\.text).joined() }
    public var narration: String {
        parts.filter { $0.number == nil }.map(\.text).joined()
            .replacing(#/ +([.,;!?，。！？；])/#, with: { String($0.1) })
            .replacing(#/ {2,}/#, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Include only cited sources when the user explicitly copies the answer.
    /// Never add a model-provided link or the user's original query.
    func copyText(results: [WebResult]) -> String? {
        var seen = Set<Int>(), citations = [String]()
        for id in parts.compactMap(\.number) where seen.insert(id).inserted {
            guard (1...5).contains(id), id <= results.count else { return nil }
            let source = results[id - 1]
            guard SearchClient.link(source.url.absoluteString) != nil else { return nil }
            citations.append("[\(id)] \(source.title)\n\(source.url.absoluteString)")
        }
        guard !citations.isEmpty else { return nil }
        return text + "\n\n" + citations.joined(separator: "\n")
    }

    init?(_ raw: String, results: [WebResult]) {
        guard raw.utf8.count <= 16_384, (1...5).contains(results.count) else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "【", with: "[").replacingOccurrences(of: "】", with: "]")
            .replacingOccurrences(of: "［", with: "[").replacingOccurrences(of: "］", with: "]")
        let lower = line.lowercased()
        guard !line.isEmpty, !line.unicodeScalars.contains(where: SearchClient.nonprinting),
              !["://", "www.", "mailto:", "javascript:", "](", "<a ", "<img", "<script"].contains(where: lower.contains) else { return nil }

        var segments = [Part]()
        var tail = line[...]
        var cites = 0, prose = false
        func append(_ words: Substring) -> Bool {
            guard !words.contains("]") else { return false }
            if words.contains(where: { $0.isLetter || $0.isNumber }) { prose = true }
            if !words.isEmpty { segments.append(Part(text: String(words), number: nil)) }
            return true
        }
        while let start = tail.firstIndex(of: "[") {
            guard append(tail[..<start]), let close = tail[start...].firstIndex(of: "]") else { return nil }
            let content = tail[tail.index(after:start)..<close]
            guard !content.isEmpty, content.utf8.count <= 26 else { return nil }
            let numbers = content.split(omittingEmptySubsequences: false, whereSeparator: { ",，、".contains($0) })
            for item in numbers {
                let token = item.trimmingCharacters(in: .whitespaces)
                guard token.utf8.count == 1, let id = Int(token), id >= 1, id <= results.count,
                      !results[id-1].excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      cites < 48 else { return nil }
                segments.append(Part(text: "[\(id)]", number: id))
                cites += 1
            }
            tail = tail[tail.index(after:close)...]
        }
        guard append(tail), cites > 0, prose else { return nil }
        parts = segments
    }
}
