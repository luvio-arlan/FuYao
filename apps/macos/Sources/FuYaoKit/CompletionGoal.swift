import Foundation

public enum CompletionOutcome: String, Sendable { case saying, done, partial, failed }

public struct FieldValue: Codable, Equatable, Sendable {
    public let label: String, text: String
    public init(label: String, text: String) { self.label = label; self.text = text }
}

/// Local only. This is a postcondition, never permission to perform an edit.
struct CompletionGoal: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case answer, unresolved, fields, draft, url }
    let kind: Kind
    var window: String?
    var fields: [FieldValue]?
    var url: String?

    struct Readback {
        var values: [String?] = []
        var savedTitle: String?
        var noSubmission = false
        var document: String?
    }

    struct Check {
        let matched: Int
        let missing: Int
        var complete: Bool { missing == 0 }
    }

    func check(_ actual: Readback) -> Check {
        let unknown = Check(matched: 0, missing: 1)
        switch kind {
        case .answer, .unresolved: return unknown
        case .url:
            guard let url, let doc = actual.document, Self.matchesURL(url, doc) else { return unknown }
            return Check(matched: 1, missing: 0)
        case .fields, .draft:
            guard let fields, !fields.isEmpty else { return unknown }
            guard actual.values.count <= fields.count, kind == .draft || actual.noSubmission else {
                return Check(matched: 0, missing: fields.count + (kind == .draft ? 1 : 0))
            }
            let matches = zip(fields, actual.values).filter { field, value in
                value?.utf8.elementsEqual(field.text.utf8) == true
            }.count
            let saved = kind == .draft && actual.noSubmission && fields.count == 1 && matches == 1
                && actual.savedTitle?.utf8.elementsEqual(fields[0].text.utf8) == true
            return Check(matched: matches + (saved ? 1 : 0),
                         missing: fields.count - matches + (kind == .draft && !saved ? 1 : 0))
        }
    }

    struct Assessment {
        let check: Check
        let text: String
        let outcome: CompletionOutcome
        let unverified: Int
    }

    /// Deliberately takes no model prose. The same decision feeds UI, history,
    /// narration and the host section of the task report.
    func assess(_ readback: Readback, loose: Int, progressed: Bool) -> Assessment {
        let check = self.check(readback)
        let complete = check.complete && loose == 0
        let outcome: CompletionOutcome = complete ? .done : (progressed || check.matched > 0 ? .partial : .failed)
        let text: String
        if check.complete && loose > 0 {
            text = L("目标已核对，仍有其他步骤需要检查。", "The requested state is verified, but other steps still need review.")
        } else {
            switch kind {
            case .draft:
                if complete { text = L("已核对标题和草稿保存状态，未提交。", "Verified the title and saved draft. Nothing submitted.") }
                else if check.matched == 1 { text = L("标题已核对，草稿保存状态还需确认。", "Title verified. Please check whether the draft was saved.") }
                else { text = L("未能核实这份草稿，请检查标题和保存状态。", "Couldn’t verify this draft. Check the title and save status.") }
            case .fields:
                text = complete ? L("已核对全部 \(check.matched) 项。", "Verified all \(check.matched) fields.")
                    : L("已核对 \(check.matched) 项，请检查表单中其余的改动。", "Verified \(check.matched) fields. Check the remaining changes.")
            case .url:
                text = complete ? L("已核对当前网址。", "Verified the current URL.")
                    : L("未能核对当前网址，请检查浏览器。", "Couldn’t verify the URL. Check the browser.")
            default:
                text = L("还不能核实请求的结果，请检查后再继续。", "Couldn’t verify the requested result. Please check before continuing.")
            }
        }
        return Assessment(check: check, text: text, outcome: outcome, unverified: max(loose, check.missing))
    }

    static func matchesURL(_ expected: String, _ actual: String) -> Bool {
        func normalized(_ text: String) -> String? {
            guard var u = URLComponents(string: text, encodingInvalidCharacters: false),
                  let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = u.host, !host.isEmpty, u.user == nil, u.password == nil else { return nil }
            u.scheme = scheme
            u.host = host.lowercased()
            if u.percentEncodedPath.isEmpty { u.percentEncodedPath = "/" }
            return u.string
        }
        guard let destination = normalized(expected) else { return false }
        return normalized(actual) == destination
    }
}

struct CompletionScope: Sendable {
    let task: String?
    let revision: UInt64
    let stops: Int

    func accepts(task: String?, revision: UInt64, stops: Int) -> Bool {
        self.task != nil && task == self.task && revision == self.revision && stops == self.stops
    }
}
