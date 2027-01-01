import CoreFFI
import Foundation

// 与 Core/crates/{fastpath,evidence} 一一对应的数据视图。

public struct SourceRef: Codable, Sendable, Hashable {
    public let file: Int?
    public let line: Int
    public let excerpt: String
}

public struct QuoteLens: Codable, Sendable, Equatable {
    public enum Sort: String, Codable, Sendable, CaseIterable {
        case unitPrice = "unit_price", goods, shipping, landed
    }

    public var sort: Sort = .unitPrice
    public var descending = false
    public var onlyItems: [String] = []
    public var exclude: [String] = []
    public init() {}
}

public struct QuoteTable: Codable, Sendable, Equatable {
    public struct Column: Codable, Sendable, Equatable, Identifiable {
        public let key: String, label: String, detail: String
        public var id: String { key }
    }

    public struct Cell: Codable, Sendable, Equatable, Identifiable {
        public enum State: String, Codable, Sendable { case read, derived, user, pending }
        public let key: String, text: String
        public let state: State
        public let refs: [SourceRef]
        public let formula: String?
        public var id: String { key }
    }

    public struct Row: Codable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let supplier: String, short: String
        public let currency: String?
        public let rank: Int?
        public let cells: [Cell]
    }

    public let headline: String, detail: String
    public let columns: [Column]
    public let rows: [Row]
    public let sortedBy: String
    public let pending: Int
    public let notes: [String]
    public let lens: QuoteLens
}

public struct TodoLens: Codable, Sendable, Equatable {
    public enum Group: String, Codable, Sendable, CaseIterable { case meeting, owner, due }
    public var group: Group = .meeting
    public var onlyOwners: [String] = []
    public init() {}
}

public struct TodoList: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let text: String
        public let owner: String?, due: String?
        public let meeting: String
        public let source: SourceRef
    }

    public struct Group: Codable, Sendable, Equatable, Identifiable {
        public let title: String, detail: String
        public let items: [Item]
        public var id: Int { items.first?.id ?? -1 }
    }

    public let headline: String, detail: String
    public let groups: [Group]
    public let total: Int
    public let pending: Int
    public let owners: [String]
    public let notes: [String]
    public let lens: TodoLens
}

public struct UserFact: Codable, Sendable, Equatable {
    public let subject: String, value: String
}

public struct AppName: Codable, Sendable, Equatable {
    public let id: String
    public let names: [String]
}

public struct ParseContext: Codable, Sendable {
    public var apps: [AppName] = []
    public var chosen: [String] = []
    public var hasAttachments = false
    public var walking = false
    /// 屏幕上有扶摇画的东西；上一句就是在画。
    public var drawing = false
    public var sketched = false
    public var tables: [String] = []
    public var documents: [String] = []
    public var quoteLens: QuoteLens?
    public var todoLens: TodoLens?
    public var suppliers: [String] = []
    public var items: [String] = []
    public var owners: [String] = []
    public var missingShipping: [String] = []
    public init() {}
}

public enum Guide: String, Decodable, Sendable {
    case numbers, fields, words, hide, nextPage, previousPage, nextField, previousField
    case chooseFiles, selectedFiles, listFiles, detachLast, detachAll
    case readNumbers, readMoreNumbers
    case walkNext, walkBack, walkRepeat, walkEnd
    case readAnswer, continueReading, copyAnswer
    case readSelection, settings, mute, help, newTask, modelSettings
    case modelInfo, useLocalModel, commandsOnly, checkCells, blankCells
    case undoFill, undoFields
    case openCopy, revealCopy, undoCopy, showDetails, hideDetails, showGaps, nextEdits, previousEdits
}

public struct Parsed: Decodable, Sendable, Equatable {
    public enum Command: Decodable, Sendable, Equatable {
        case openApp(id: String, name: String, settled: Bool)
        case removeApp(id: String, name: String)
        /// `id` 为空表示用户眼前这一个。
        case quitApp(id: String, name: String)
        case openUrl(String)
        case search(query: String, appId: String?)
        case menu(String)
        case scroll(direction: String, amount: String)
        case click(String)
        case typeText(String)
        case guide(Guide)
        case pick(Int)
        case point(String)
        case pressKey(String)
        case tableRow(number: Int, point: Bool)
        case atRow(label: String, within: String, point: Bool)
        case requestField(String)
        case fill([FieldValue], sheet: Bool, worksheet: String?)
        case mergeSheet(key: String?, source: String?, template: String?, sheet: String?, sourceSheet: String?, verifyTemplate: Bool)
        case reportInputs([Int])
        case quotes, todos
        case quoteLens(QuoteLens)
        case todoLens(TodoLens)
        case fact(UserFact)
        case trash(count: Int?)
        case sketch(shape: String, color: String?, text: String?, size: Int)
        case restyle(color: String?, scale: Int, dx: Int, dy: Int)
        case eraseSketch(all: Bool)
        case undo, stop

        private enum K: String, CodingKey {
            case mode, number, key, fields, sheet, source, template, sourceSheet, worksheet, verifyTemplate
            case within, point, count, indices
            case shape, color, size, scale, dx, dy, all
            case kind, appId, name, settled, url, query, command, direction, amount, label, text, lens, subject, value
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            func s(_ k: K) throws -> String { try c.decode(String.self, forKey: k) }
            switch try s(.kind) {
            case "openApp": self = .openApp(id: try s(.appId), name: try s(.name), settled: try c.decode(Bool.self, forKey: .settled))
            case "removeApp": self = .removeApp(id: try s(.appId), name: try s(.name))
            case "quitApp": self = .quitApp(id: try s(.appId), name: try s(.name))
            case "openUrl": self = .openUrl(try s(.url))
            case "search": self = .search(query: try s(.query), appId: try c.decodeIfPresent(String.self, forKey: .appId))
            case "menu": self = .menu(try s(.command))
            case "scroll": self = .scroll(direction: try s(.direction), amount: try s(.amount))
            case "click": self = .click(try s(.label))
            case "typeText": self = .typeText(try s(.text))
            case "guide": self = .guide(try c.decode(Guide.self, forKey: .mode))
            case "pick": self = .pick(try c.decode(Int.self, forKey: .number))
            case "point": self = .point(try s(.label))
            case "pressKey": self = .pressKey(try s(.key))
            case "tableRow": self = .tableRow(number: try c.decode(Int.self, forKey: .number), point: try c.decode(Bool.self, forKey: .point))
            case "atRow": self = .atRow(label: try s(.label), within: try s(.within), point: try c.decode(Bool.self, forKey: .point))
            case "requestField": self = .requestField(try s(.label))
            case "fill": self = .fill(try c.decode([FieldValue].self, forKey: .fields), sheet: try c.decode(Bool.self, forKey: .sheet),
                                            worksheet: try c.decodeIfPresent(String.self, forKey: .worksheet))
            case "mergeSheet": self = .mergeSheet(key: try c.decodeIfPresent(String.self, forKey: .key), source: try c.decodeIfPresent(String.self, forKey: .source),
                                                   template: try c.decodeIfPresent(String.self, forKey: .template),
                                                   sheet: try c.decodeIfPresent(String.self, forKey: .sheet),
                                                   sourceSheet: try c.decodeIfPresent(String.self, forKey: .sourceSheet),
                                                   verifyTemplate: try c.decodeIfPresent(Bool.self, forKey: .verifyTemplate) ?? false)
            case "reportInputs": self = .reportInputs(try c.decode([Int].self, forKey: .indices))
            case "quotes": self = .quotes
            case "todos": self = .todos
            case "quoteLens": self = .quoteLens(try c.decode(QuoteLens.self, forKey: .lens))
            case "todoLens": self = .todoLens(try c.decode(TodoLens.self, forKey: .lens))
            case "fact": self = .fact(.init(subject: try s(.subject), value: try s(.value)))
            case "trash": self = .trash(count: try c.decodeIfPresent(Int.self, forKey: .count))
            case "sketch": self = .sketch(shape: try s(.shape), color: try c.decodeIfPresent(String.self, forKey: .color),
                                           text: try c.decodeIfPresent(String.self, forKey: .text), size: try c.decode(Int.self, forKey: .size))
            case "restyle": self = .restyle(color: try c.decodeIfPresent(String.self, forKey: .color), scale: try c.decode(Int.self, forKey: .scale),
                                             dx: try c.decode(Int.self, forKey: .dx), dy: try c.decode(Int.self, forKey: .dy))
            case "eraseSketch": self = .eraseSketch(all: try c.decode(Bool.self, forKey: .all))
            case "undo": self = .undo
            case "stop": self = .stop
            case let k: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: k)
            }
        }

    }

    public let commands: [Command]
    public let unresolved: [String]
}

/// Stateless calls. Keep document decoding, projection and export off the main actor.
public enum Skills {
    struct Material: Encodable { let name: String, text: String }

    public struct Quotes: Decodable, Sendable {
        public let table: QuoteTable
        public let suppliers: [String], items: [String], missingShipping: [String]
        public fileprivate(set) var bytes: Data?
        private enum CodingKeys: String, CodingKey { case table, suppliers, items, missingShipping }
    }

    public struct Todos: Decodable, Sendable {
        public let list: TodoList
        public fileprivate(set) var bytes: Data?
        private enum CodingKeys: String, CodingKey { case list }
    }

    struct Turn: Decodable, Sendable {
        let scope: Interaction
        let body: String
        let parsed: Parsed
        let answer: String?
        var form: FormPlan? = nil
    }

    static func completionGoal(_ text: String) -> CompletionGoal {
        struct R: Encodable { let op = "completionGoal"; let text: String }
        // A mismatched library must never license a success claim.
        return (try? call(R(text: text))) ?? CompletionGoal(kind: .unresolved)
    }

    static func resolve(_ text: String, _ context: ParseContext, previous: Interaction) throws -> Turn {
        struct R: Encodable { let op = "resolve"; let text: String; let context: ParseContext; let previous: Interaction }
        let turn: Turn = try call(R(text: text, context: context, previous: previous))
        guard turn.form?.matches(turn, raw: text) ?? (turn.scope != .form) else {
            throw RustCoreError.rejected(L("无法核对字段来源，请重新指定。", "Could not verify the field values. Specify each field again."))
        }
        return turn
    }

    /// ASR-only candidates for a local question. The core cannot issue a
    /// command on this path. A negative submission limit is mandatory.
    static func voiceDraft(_ text: String) -> [FieldValue] {
        guard text.utf8.count <= 512 else { return [] }
        let lower = text.lowercased()
        guard lower.contains("田入") || lower.hasPrefix("said ") || lower.hasPrefix("send ") else { return [] }
        struct R: Encodable { let op = "voiceDraft"; let text: String }
        return (try? call(R(text: text))) ?? []
    }

    /// Only display names cross this boundary. Never supply field contents,
    /// user replies, stable identifiers or hidden aliases.
    static func matchControls(_ queries: [String], labels: [String], fields: Bool) -> [[Int]] {
        struct R: Encodable { let op = "matchControls"; let queries: [String]; let labels: [String]; let fields: Bool }
        return (try? call(R(queries: queries, labels: labels, fields: fields))) ?? []
    }

    static func matchRow(_ label: String, within: String, labels: [String], groups: [[String]]) -> [Int] {
        struct R: Encodable { let op = "matchRow"; let label, within: String; let labels: [String]; let groups: [[String]] }
        return (try? call(R(label: label, within: within, labels: labels, groups: groups))) ?? []
    }

    public static func parse(_ text: String, _ context: ParseContext) -> Parsed {
        struct R: Encodable { let op = "parse"; let text: String; let context: ParseContext }
        return (try? call(R(text: text, context: context))) ?? Parsed(commands: [], unresolved: [text])
    }

    static func fixedAmount(_ value: String) -> String? {
        struct Request: Encodable { let op = "fixedAmount"; let value: String }
        struct Response: Decodable { let amount: String? }
        let response: Response? = try? call(Request(value: value))
        return response?.amount
    }

    #if !FUYAO_PORTABLE
    public static func quotes(_ files: [MaterialFile], user: [UserFact], lens: QuoteLens, export: Bool = false, english: Bool = AppLanguage.usesEnglish) throws -> Quotes {
        struct R: Encodable { let op = "quotes"; let materials: [Material]; let user: [UserFact]; let lens: QuoteLens; let export: Bool; let language: String }
        return try report(R(materials: materials(files), user: user, lens: lens, export: export, language: english ? "en" : "zh"), bytes: \Quotes.bytes)
    }

    public static func todos(_ files: [MaterialFile], lens: TodoLens, export: Bool = false, english: Bool = AppLanguage.usesEnglish) throws -> Todos {
        struct R: Encodable { let op = "todos"; let materials: [Material]; let lens: TodoLens; let export: Bool; let language: String }
        return try report(R(materials: materials(files), lens: lens, export: export, language: english ? "en" : "zh"), bytes: \Todos.bytes)
    }

    static var reportLimit: RustCoreError {
        .rejected(L("材料过大，无法完整生成报告。请拆成小份再试。", "These files are too large for one report. Try a smaller batch."))
    }

    private static func materials(_ files: [MaterialFile]) throws -> [Material] {
        // Avoid first encoding a large batch into a JSON request we cannot use.
        if let partial = files.first(where: \.incompletePreview) {
            throw RustCoreError.rejected(L("\(partial.name) 只读到了部分内容。请将要处理的工作表另存为 CSV 再试。",
                                        "\(partial.name) was only partially read. Save the sheet as CSV and try again."))
        }
        guard files.count <= 128,
              files.reduce(0, { $0 + $1.text.utf8.count }) <= 16 * 1024 * 1024,
              files.reduce(0, { $0 + $1.lineCount }) <= 100_000 else { throw reportLimit }
        return files.map { Material(name: $0.referenceName, text: $0.text) }
    }

    private static func report<T: Decodable>(_ request: some Encodable, bytes: WritableKeyPath<T,Data?>) throws -> T {
        let data = try JSONEncoder().encode(request)
        let result = data.withUnsafeBytes { fuya_report_call($0.bindMemory(to: UInt8.self).baseAddress, data.count) }
        defer { fuya_sheet_free(result) }
        guard let p = result.json else { throw RustCoreError.handleUnavailable }
        let reply = try JSONDecoder().decode(Reply<T>.self, from: Data(bytes: p, count: strlen(p)))
        guard var view = reply.ok else {
            if reply.error == "reportLimit" { throw reportLimit }
            throw RustCoreError.rejected(L("无法完整生成报告。请检查材料格式。", "Couldn’t generate the report. Check the source files."))
        }
        if let buffer = result.bytes { view[keyPath: bytes] = Data(bytes: buffer, count: result.len) }
        return view
    }

    #endif

    private struct Reply<T: Decodable>: Decodable { let ok: T?; let error: String? }

    private static func call<T: Decodable>(_ request: some Encodable) throws -> T {
        let data = try JSONEncoder().encode(request)
        let p = data.withUnsafeBytes { fuya_skill_call($0.bindMemory(to: CChar.self).baseAddress, data.count) }
        guard let p else { throw RustCoreError.handleUnavailable }
        defer { fuya_string_free(p) }
        let reply = try JSONDecoder().decode(Reply<T>.self, from: Data(bytes: p, count: strlen(p)))
        guard let ok = reply.ok else { throw RustCoreError.rejected(reply.error ?? "") }
        return ok
    }
}

