import Foundation

/// Typed reports keep user-supplied labels out of the command interpreter.
/// Only the current source set can be used for follow-ups or for restoring a view.
enum OfficePlan: Equatable, Sendable {
    case quotes(QuoteLens, [UserFact])
    case todos(TodoLens)

    var quote: QuoteLens? { if case .quotes(let l, _) = self { l } else { nil } }
    var facts: [UserFact] { if case .quotes(_, let f) = self { f } else { [] } }
    var todo: TodoLens? { if case .todos(let l) = self { l } else { nil } }

    func fileName(english: Bool) -> String {
        switch self {
        case .quotes: english ? "Quote comparison.xlsx" : "报价核对.xlsx"
        case .todos: english ? "Meeting tasks.docx" : "会议待办汇总.docx"
        }
    }
}

struct OfficeSource: Sendable {
    struct Input: Equatable, Sendable {
        let url: URL
        let digest: String
        init(_ file: MaterialFile) { url = file.url; digest = file.sha256 }
    }
    var plan: OfficePlan
    let inputs: [Input]
    /// Slots are resolved once, in the user's spoken order. A later sort
    /// or correction can only narrow or reuse this exact source set.
    let selection: [Int]
    var sheets: [URL: String] = [:]
    func files(in materials: [MaterialFile]) -> [MaterialFile] {
        guard matches(materials), selection.allSatisfy(materials.indices.contains) else { return [] }
        return selection.map { materials[$0] }
    }
    func matches(_ files: [MaterialFile]) -> Bool {
        inputs.elementsEqual(files) { $0 == Input($1) }
    }
}

struct OfficeView: Sendable {
    let result: TaskEngine.Result
    var sources: [MaterialFile] = []
    var suppliers: [String] = []
    var items: [String] = []
    var missingShipping: [String] = []
}

private struct OfficeOutput: Sendable {
    let view: OfficeView
    let bytes: Data?
    let hash: String?
    let url: URL?
}

/// Export is CPU and memory intensive for larger attachments. Serialize the
/// pure projections, discard cancelled work on both sides of the native call,
/// and keep all file mutations in the existing verified actuator.
private actor OfficeWorker {
    static let shared = OfficeWorker()

    func render(_ plan: OfficePlan, originals: [MaterialFile], sheets: [URL: String], save: Bool, english: Bool,
                reusable: URL?, original: String?) throws -> OfficeOutput {
        try Task.checkCancellation()
        var files = [MaterialFile]()
        var remaining = 16 * 1024 * 1024
        for input in originals {
            try Task.checkCancellation()
            let file: MaterialFile
            if input.isWorkbook {
                guard let sheet = sheets[input.url] else { throw WorkbookError(code:"sheet") }
                file = try input.reportRows(in: sheet)
            } else { file = input }
            remaining -= file.text.utf8.count
            guard remaining >= 0 else { throw Skills.reportLimit }
            files.append(file)
        }
        var view: OfficeView
        let bytes: Data?
        switch plan {
        case .quotes(let lens, let facts):
            let r = try Skills.quotes(files, user: facts, lens: lens, export: save, english: english)
            try Task.checkCancellation()
            guard !r.table.rows.isEmpty else {
                throw RustCoreError.rejected(L("这些文件里没有读到报价，需要有品名和单价两列。", "No quotes found. Include Item and Unit price columns."))
            }
            view = OfficeView(result: .quotes(r.table), suppliers: r.suppliers, items: r.items, missingShipping: r.missingShipping)
            bytes = r.bytes
        case .todos(let lens):
            let r = try Skills.todos(files, lens: lens, export: save, english: english)
            try Task.checkCancellation()
            guard r.list.total > 0 || !lens.onlyOwners.isEmpty else {
                throw RustCoreError.rejected(L("没有读到待办，请用“行动项”“待办”或未勾选的复选框标明。", "No tasks found. Label tasks “Action item” or “To do”, or use unchecked boxes."))
            }
            view = OfficeView(result: .todos(r.list))
            bytes = r.bytes
        }
        try Task.checkCancellation()
        view.sources = files
        guard save else { return OfficeOutput(view: view, bytes: nil, hash: nil, url: nil) }
        guard let bytes, !bytes.isEmpty else {
            throw RustCoreError.rejected(L("文件未生成，原件保持不变。", "Couldn’t create the report. Originals are unchanged."))
        }
        let url = TaskEngine.availableDestination(plan.fileName(english: english), beside: files.first?.url,
                                                  reusable: reusable, original: original)
        return OfficeOutput(view: view, bytes: bytes, hash: MaterialFile.hash(bytes), url: url)
    }
}

extension TaskEngine {
    public var preparingReport: Bool { officeTask != nil }
    /// Corrections can arrive between projection and the committed write.
    /// Bind only to the current turn, never a cancelled or unrelated report.
    var projectedOffice: OfficeSource? {
        if let preparingOffice { return preparingOffice }
        guard let step = steps.last, step.turn == turn, step.status == .waiting || step.status == .running,
              let source = pendingVersions[step.id]?.office, source.matches(materials) else { return nil }
        return source
    }

    var activeOffice: OfficeSource? {
        guard let source = version?.office, source.matches(materials) else { return nil }
        return source
    }

    var currentOffice: OfficePlan? { activeOffice?.plan }
    func cancelReport() {
        officeTask?.cancel()
        if officeTask != nil, localReply != nil { cancelLocalReply() }
        officeTask = nil
        preparingOffice = nil
    }

    func clearOfficeView() {
        if answer?.reportAnswer == true { answer = nil }
        reportReading = nil
        reportFiles = []
        result = .none
        (context.quoteLens, context.todoLens) = (nil, nil)
        (context.suppliers, context.items, context.owners, context.missingShipping) = ([], [], [], [])
    }

    func presentOffice(_ view: OfficeView) {
        reportFiles = view.sources
        result = view.result
        (context.suppliers, context.items, context.missingShipping) = (view.suppliers, view.items, view.missingShipping)
        switch result {
        case .quotes(let table): (context.quoteLens, context.todoLens, context.owners) = (table.lens, nil, [])
        case .todos(let list): (context.quoteLens, context.todoLens, context.owners) = (nil, list.lens, list.owners)
        case .none: clearOfficeView()
        }
    }

    /// A language change may re-render the inspector. The saved file stays intact.
    public func refreshReport() {
        guard !preparingReport, let plan = currentOffice else { return }
        renderOffice(plan, save: false)
    }

    func renderOffice(_ plan: OfficePlan, save: Bool, selection: [Int]? = nil, continuing: OfficeSource? = nil) {
        cancelReport()
        var source = OfficeSource(plan: plan, inputs: materials.map(OfficeSource.Input.init),
                                  selection: selection ?? activeOffice?.selection ?? Array(materials.indices))
        let earlier = continuing ?? activeOffice
        if let earlier, earlier.selection == source.selection, earlier.matches(materials) {
            source.sheets = earlier.sheets
        }
        let files = source.files(in: materials)
        guard !files.isEmpty else {
            notice = Notice(kind: .attention, text: AttachmentScope.Issue.missing.localizedDescription)
            return
        }
        let english = AppLanguage.usesEnglish, instruction = rev, expectedTurn = turn
        let reusable = activeOffice?.selection == source.selection && activeOffice?.sheets == source.sheets ? output : nil
        let original = savedHash, previous = version?.actionId
        let started = Ledger.now
        preparingOffice = source
        if save { route = .local }
        officeTask = Task { [weak self, source] in
            var source = source
            do {
                for file in files where file.isWorkbook && source.sheets[file.url] == nil {
                    guard let self, !Task.isCancelled else { return }
                    guard save, let name = try await self.chooseSheet(file, named: nil, source: true) else {
                        throw WorkbookError(code:"sheet")
                    }
                    try Task.checkCancellation()
                    self.phase = .idle
                    source.sheets[file.url] = name
                    self.preparingOffice = source
                }
                let generated = try await OfficeWorker.shared.render(plan, originals: files, sheets:source.sheets, save: save, english: english,
                                                                     reusable: reusable, original: original)
                guard let self, !Task.isCancelled else { return }
                self.finishProjection()
                guard expectedTurn == self.turn, self.rev == instruction, previous == self.version?.actionId,
                      source.matches(self.materials) else { return }
                self.ledger.log("report_projected", ["ms": Ledger.now - started, "count": files.count])
                guard save else { self.presentOffice(generated.view); return }
                self.saveReport(generated, source: source)
                self.claim()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.finishProjection()
                self.notice = Notice(kind: .attention, text: error.localizedDescription)
                if save { self.claim() }
            }
        }
    }

    private func finishProjection() {
        officeTask = nil
        preparingOffice = nil
    }

    private func saveReport(_ report: OfficeOutput, source: OfficeSource) {
        guard let bytes = report.bytes, let url = report.url, let hash = report.hash else { return }
        notice = nil
        let selected = source.files(in: materials)
        guard !selected.isEmpty else { return }
        let count = L("\(selected.count) 份材料", selected.count == 1 ? "1 file" : "\(selected.count) files")
        let files = FileEffects(checking: selected, results: [(url, hash)])
        if output == url, hash == savedHash, let version, version.office?.matches(materials) == true {
            // Checking the inputs alone would allow presenting a stale file
            // which changed since destination selection.
            let id = propose("read", target: Target(kind: "file", label: url.lastPathComponent),
                             effect: files.goal, title: L("核对 \(url.lastPathComponent)", "Verify \(url.lastPathComponent)"),
                             appId: nil, files: files)
            pendingVersions[id] = Version(actionId: version.actionId, output: url, hash: hash,
                                          office: source, report: report.view, verifiedBy: id)
            return
        }
        let inputs = FileEffects(checking: selected)
        propose("read", target: Target(kind: "file", label: count), effect: inputs.goal,
                title: L("读取 \(count)", "Read \(count)"), appId: nil, files: inputs)
        let id = propose("save", target: Target(kind: "file", ref: url.path, label: url.lastPathComponent),
                         effect: files.goal, title: L("写入 \(url.lastPathComponent)", "Save \(url.lastPathComponent)"),
                         appId: nil, payload: bytes, files: files)
        actuator.originals[id] = version?.output == url ? version?.hash : "absent"
        pendingVersions[id] = Version(actionId: id, output: url, hash: hash, office: source, report: report.view)
    }

    /// A detail button is a typed operation on an already-verified report.
    /// Even a name like “delete all files” is only a data value.
    @discardableResult
    private func adjustOffice(_ plan: OfficePlan, action: String) -> Bool {
        guard !busy, confirmation == nil, consent == nil, question == nil, interaction == .auto,
              delivery != nil, let current = currentOffice, current != plan else { return false }
        cancelDelivery()
        voice.hush()
        begin(action, source: "keyboard")
        (answer, recalled, route) = (nil, nil, .local)
        renderOffice(plan, save: true)
        return true
    }

    @discardableResult
    public func sortQuotes(_ sort: QuoteLens.Sort, from table: QuoteTable) -> Bool {
        guard case .quotes(let active) = result, active == table, let plan = currentOffice else { return false }
        var lens = table.lens
        lens.sort = sort
        lens.descending = false
        return adjustOffice(.quotes(lens, plan.facts), action: L("调整报价排序", "Sort the quotes"))
    }

    @discardableResult
    public func setShipping(_ value: String, for row: QuoteTable.Row, from table: QuoteTable) -> Bool {
        let raw = value.trimmingCharacters(in: .whitespaces)
        guard raw.utf8.count <= 32, let amount = Skills.fixedAmount(raw), case .quotes(let active) = result,
              active == table, table.rows.contains(row), let plan = currentOffice,
              context.suppliers.filter({ $0.caseInsensitiveCompare(row.supplier) == .orderedSame }).count == 1 else { return false }
        var facts = plan.facts.filter { $0.subject != row.supplier }
        facts.append(UserFact(subject: row.supplier, value: amount))
        return adjustOffice(.quotes(table.lens, facts), action: L("更新整单运费", "Update order shipping"))
    }

    @discardableResult
    public func groupTasks(_ group: TodoLens.Group, from list: TodoList) -> Bool {
        guard case .todos(let active) = result, active == list else { return false }
        var lens = list.lens
        lens.group = group
        return adjustOffice(.todos(lens), action: L("调整待办分组", "Group tasks"))
    }

    @discardableResult
    public func filterTasks(_ owner: String, from list: TodoList) -> Bool {
        guard case .todos(let active) = result, active == list, list.owners.contains(owner) else { return false }
        var lens = list.lens
        lens.onlyOwners = lens.onlyOwners == [owner] ? [] : [owner]
        return adjustOffice(.todos(lens), action: L("筛选待办", "Filter tasks"))
    }
}
