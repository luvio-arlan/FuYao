import Foundation

/// The continuation belongs to one local operation. Workbook options and
/// missing form values cannot run commands or enter the model conversation.
extension TaskEngine {
    struct LocalReply {
        static let size = 4
        let id: UUID
        let title: String
        let kind: Kind
        enum Kind {
            case selection([String])
            case field, draft
        }
        var names: [String] {
            switch kind {
            case .selection(let items): items
            case .draft: [L("确认填写", "Confirm fill")]
            case .field: []
            }
        }
        let resume: CheckedContinuation<String, Error>
        var page = 0

        var prompt: Question {
            if case .field = kind { return Question(text: title, options: [], localValue: true) }
            let start = page * Self.size
            return Question(text: title, options: Array(names.dropFirst(start).prefix(Self.size)),
                            page: page, pages: (names.count + Self.size - 1) / Self.size,
                            localCheck: names.count == 1)
        }
    }

    func chooseSheet(_ file: MaterialFile, named: String?, source: Bool = false) async throws -> String? {
        try Task.checkCancellation()
        guard file.isWorkbook else {
            guard named == nil else { throw WorkbookError(code: "sheet") }
            return nil
        }
        if let named {
            guard let exact = file.resolvedSheet(named) else { throw WorkbookError(code: "sheet") }
            return exact
        }
        if file.sheets.count == 1 { return file.sheets.first }
        guard !file.sheets.isEmpty, localReply == nil, question == nil, interaction == .auto || (source && interaction == .ask),
              !textOnly, confirmation == nil, consent == nil, materials.contains(file) else { throw AX.Failure.refused }
        let title = source
            ? L("从 \(file.name) 的哪张表读取？", "Which sheet in \(file.name) should I read?")
            : L("填入 \(file.name) 的哪张表？", "Which sheet in \(file.name) should I fill?")
        return try await chooseLocalItem(title, names: file.sheets)
    }

    func chooseAttachment(_ candidates: [MaterialFile], source: Bool = false) async throws -> MaterialFile {
        try Task.checkCancellation()
        if candidates.count == 1, let file = candidates.first { return file }
        let names = candidates.map(\.name)
        guard !names.isEmpty, Set(names.map { $0.lowercased() }).count == names.count else {
            throw Brain.Refusal(text: L("有重名附件，请先移除多余的文件。", "Remove the duplicate filenames and try again."))
        }
        let title = source ? L("从哪份文件读取？", "Which file should I read?")
                           : L("填入哪份文件？", "Which file should I fill?")
        let selection = try await chooseLocalItem(title, names: names)
        guard let file = candidates.first(where: { $0.name == selection }),
              materials.contains(file) else { throw CancellationError() }
        return file
    }

    func chooseLocalItem(_ title: String, names: [String]) async throws -> String {
        guard !names.isEmpty else { throw AX.Failure.refused }
        return try await askLocally(title, kind: .selection(names))
    }

    func requestLocalValue(_ title: String) async throws -> String {
        try await askLocally(title, kind: .field)
    }

    func checkSpokenDraft(_ title: String) async throws {
        _ = try await askLocally(title, kind: .draft)
    }

    private func askLocally(_ title: String, kind: LocalReply.Kind) async throws -> String {
        try Task.checkCancellation()
        let allowed = switch kind {
        case .draft: interaction == .form && materials.isEmpty
        case .field: interaction.canDriveDesktop
        case .selection: interaction == .auto || interaction == .ask
        }
        let scope = interaction
        guard localReply == nil, question == nil, allowed, !textOnly,
              confirmation == nil, consent == nil, !importing else { throw AX.Failure.refused }
        let revision = rev
        let ticket = UUID()
        let selected: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                localReply = LocalReply(id: ticket, title: title, kind: kind, resume: continuation)
                presentLocalReply()
                if Task.isCancelled { cancelLocalReply(ticket) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelLocalReply(ticket) }
        }
        try Task.checkCancellation()
        guard rev == revision, interaction == scope, !textOnly else { throw CancellationError() }
        if case .selection(let items) = kind, !items.contains(selected) { throw CancellationError() }
        return selected
    }

    private func presentLocalReply() {
        guard let q = localReply?.prompt else { return }
        notice = nil
        phase = .asking
        question = q
        guard micLive else { return }
        Task { [weak self] in
            guard let self, self.question?.id == q.id else { return }
            await self.dictation.updateHints(self.hints)
        }
        if Prefs.shared.speaks {
            if q.localValue || q.localCheck { voice.say(q.text); return }
            let options = q.options.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "。")
            let next = q.page + 1 < q.pages ? L("还可以说“下一页”。", "Or say “next page”.") : ""
            voice.say(q.text + " " + options + "。 " + next)
        }
    }

    func cancelLocalReply(_ ticket: UUID? = nil) {
        guard let current = localReply, ticket == nil || current.id == ticket else { return }
        localReply = nil
        question = nil
        voice.hush()
        phase = .idle
        current.resume.resume(throwing: CancellationError())
    }

    func selectLocalItem(_ name: String) {
        guard let current = localReply else { return }
        switch current.kind {
        case .selection, .draft: guard current.names.contains(name) else { return }
        case .field:
            guard !name.isEmpty, name.utf8.count <= 1024, name.rangeOfCharacter(from: .controlCharacters) == nil else {
                notice = Notice(kind: .ask, text: L("请只填一行。", "Use a single short line."))
                return
            }
        }
        localReply = nil
        voice.hush()
        question = nil
        notice = nil
        phase = .working
        current.resume.resume(returning: name)
    }

    public func changeQuestionPage(_ offset: Int, questionID: UUID) {
        guard let q = question, q.id == questionID, localReply != nil,
              offset == 1 || offset == -1, (0..<q.pages).contains(q.page + offset) else { return }
        localReply?.page += offset
        presentLocalReply()
    }

    func answerLocalReply(_ text: String, parsed: Parsed, spoken: Bool) {
        guard let current = localReply, let q = question else { return }
        let verdict = Self.verdict(text, spoken: spoken)
        if verdict == false { return stop() }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase = raw.trimmingCharacters(in: CharacterSet(charactersIn: "。.!！")).lowercased()
        if case .draft = current.kind {
            if ["确认","确认填写","只填不提交","confirm","confirm fill","fill it in"].contains(phrase),
               let name = current.names.first { return selectLocalItem(name) }
            if ["再读一遍","repeat","read again"].contains(phrase) { return presentLocalReply() }
            notice = Notice(kind: .ask, text: L("请说“确认填写”或“取消”。", "Say “confirm fill” or “cancel”."))
            return
        }
        if q.localCheck, let name = current.names.first,
           ["确认","确定","可以","是的","对的","就这个","就这份","confirm","yes","ok","okay","use it"].contains(phrase) {
            return selectLocalItem(name)
        }
        switch phrase {
        case "下一页", "下一组", "下一批", "next page", "next": return changeQuestionPage(1, questionID: q.id)
        case "上一页", "上一组", "上一批", "previous page", "previous": return changeQuestionPage(-1, questionID: q.id)
        case "再读一遍", "读出选项", "repeat options", "read options": return presentLocalReply()
        default: break
        }
        if parsed.unresolved.isEmpty, parsed.commands.count == 1 {
            switch parsed.commands[0] {
            case .pick(let n): return answerOption(n, questionID: q.id, source: spoken ? "voice" : "keyboard")
            case .guide(.nextPage): return changeQuestionPage(1, questionID: q.id)
            case .guide(.previousPage): return changeQuestionPage(-1, questionID: q.id)
            case .guide(.readNumbers): return presentLocalReply()
            default: break
            }
        }
        let name = spoken ? phrase : raw
        let matches = current.names.filter { $0.caseInsensitiveCompare(name) == .orderedSame }
        if matches.count == 1, let match = matches.first { return selectLocalItem(match) }
        let hint = q.localCheck
            ? L("请说“确认”或“取消”。", "Say “confirm” or “cancel”.")
            : L("请说名称或当前页的编号。", "Say a name or a number on this page.")
        notice = Notice(kind: .ask, text: hint)
        if micLive && spoken && Prefs.shared.speaks { voice.say(hint, requested: true) }
    }
}

extension MaterialFile {
    func resolvedSheet(_ name: String) -> String? {
        let matches = sheets.filter { $0.caseInsensitiveCompare(name) == .orderedSame }
        return matches.count == 1 ? matches.first : nil
    }
}
