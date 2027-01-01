import Foundation

/// An upper bound carried with a single resolver turn. Never replay the
/// offsets against history, speech partials, model prose or a normalized copy.
struct FormPlan: Decodable, Sendable {
    enum Action: String, Decodable, Sendable { case preview, requestField, fill, saveDraft }
    struct Source: Decodable, Sendable {
        let start: Int
        let end: Int
    }

    let action: Action
    let allowSubmit: Bool
    let explicitLimit: Bool
    let values: [Source]

    func matches(_ turn: Skills.Turn, raw: String) -> Bool {
        guard !allowSubmit else { return false }
        let commands = turn.parsed.commands
        if action == .preview {
            return values.isEmpty && (turn.scope == .guide || turn.scope == .form && commands.isEmpty)
        }
        guard turn.parsed.unresolved.isEmpty, commands.count == 1 else { return false }
        switch (action, commands[0]) {
        case (.fill, .fill(let fields, false, nil)):
            guard turn.scope == .form, values.count == fields.count, (1...24).contains(fields.count) else { return false }
            let input = Array(raw.utf8)
            var previousEnd = 0
            for (field, source) in zip(fields, values) {
                guard source.start >= previousEnd, source.start < source.end, source.end <= input.count,
                      input[source.start..<source.end].elementsEqual(field.text.utf8) else { return false }
                previousEnd = source.end
            }
            return true
        case (.requestField, .requestField):
            return turn.scope == .form && values.isEmpty
        case (.saveDraft, .click(let name)):
            return turn.scope == .auto && values.isEmpty &&
                Skills.matchControls(["保存草稿"], labels: [name], fields: false) == [[0]]
        default:
            return false
        }
    }
}
