import Foundation

extension TaskEngine {
    func usesSheet(_ values: [FieldValue]) -> Bool {
        materials.contains { $0.isWorkbook } &&
        values.contains { $0.label.wholeMatch(of: #/[A-Za-z]{1,3}[1-9][0-9]{0,6}/#) != nil }
    }

    func fillSheet(_ values: [FieldValue], sheet: String? = nil) async throws {
        let choices = materials.filter(\.isWorkbook)
        guard !choices.isEmpty else {
            throw Brain.Refusal(text: L("请先添加要填写的 Excel 工作簿。", "Attach an Excel workbook to fill."))
        }
        let book = try await chooseAttachment(choices)
        var spec: [String: Any] = ["op": "fill", "changes": values.map { ["cell": $0.label, "value": $0.text] }]
        spec["sheet"] = try await chooseSheet(book, named: sheet)
        let request = try JSONSerialization.data(withJSONObject: spec)
        _ = try await proposeSheet(book: book, request: request)
    }

    func matchSheet(_ givenKey: String?, from: String? = nil, into: String? = nil,
                    sheet: String? = nil, sourceSheet: String? = nil, verifyTemplate: Bool = false) async throws {
        let options = materials.filter { $0.isWorkbook || $0.isTable }
        let book: MaterialFile, source: MaterialFile
        if from != nil || into != nil {
            // A name identifies a supplied attachment. It can never be
            // interpreted as a path, or fall back to a different file.
            func unique(_ name: String?) -> MaterialFile? {
                guard let name else { return nil }
                let found = options.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                return found.count == 1 ? found.first : nil
            }
            guard let b = unique(into), b.isWorkbook, let s = unique(from), s.url != b.url else {
                throw Brain.Refusal(text: L("请确认名单和模板的文件名，各添加一份。", "Check the filenames and attach one copy of each file."))
            }
            (book, source) = (b, s)
            if verifyTemplate {
                _ = try await chooseLocalItem(L("用 \(source.name) 填写 \(book.name) 的副本？", "Fill a copy of \(book.name) from \(source.name)?"),
                                              names: [book.name])
            }
        } else {
            let books = options.filter(\.isWorkbook)
            guard let key = givenKey else { throw WorkbookError(code: "table") }
            guard options.count >= 2, !books.isEmpty else {
                throw Brain.Refusal(text: L("请添加模板和含「\(key)」列的名单。", "Attach a template and a list with a “\(key)” column."))
            }
            let templates = books.filter {
                $0.url.deletingPathExtension().lastPathComponent.lowercased() == "template" ||
                $0.url.deletingPathExtension().lastPathComponent == "模板"
            }
            // Extra attachments change the set of plausible inputs. Do not
            // silently choose whichever was imported first.
            book = try await chooseAttachment(options.count == 2 && templates.count == 1 ? templates : books)
            source = try await chooseAttachment(options.filter { $0.url != book.url }, source: true)
        }
        let (request, key) = try await matchRequest(givenKey, book: book, source: source, sheet: sheet, sourceSheet: sourceSheet)
        _ = try await proposeSheet(book: book, source: source, key: key, request: request)
    }

    private func matchRequest(_ givenKey: String?, book: MaterialFile, source: MaterialFile,
                              sheet: String?, sourceSheet: String?) async throws -> (Data, String) {
        // Validate both names before asking either question. A typo on the
        // source must not send a user through the target picker first.
        if let sourceSheet, source.resolvedSheet(sourceSheet) == nil { throw WorkbookError(code: "sheet") }
        var spec: [String: String] = ["format": source.format]
        spec["sheet"] = try await chooseSheet(book, named: sheet)
        spec["sourceSheet"] = try await chooseSheet(source, named: sourceSheet, source: true)
        let key: String
        if let givenKey {
            key = givenKey
        } else {
            spec["op"] = "keys"
            key = try await chooseKey(book: book, source: source, spec: spec)
        }
        spec["key"] = key
        spec["op"] = "match"
        return (try JSONSerialization.data(withJSONObject: spec), key)
    }

    /// The model can name an attachment and propose values. Only the platform
    /// creates a destination and only the gate can authorize the reviewed bytes.
    @discardableResult
    func proposeSheet(book: MaterialFile, source: MaterialFile? = nil, key: String? = nil, request: Data, permitted: AttachmentScope? = nil) async throws -> Step {
        let model = permitted != nil
        if let permitted {
            guard permitted.files.contains(book), source.map({ permitted.files.contains($0) }) ?? true,
                  permitted.files.allSatisfy(materials.contains) else { throw AX.Failure.refused }
        }
        guard interaction == .auto, !textOnly, book.isWorkbook, materials.contains(book),
              source.map({ $0.url != book.url && materials.contains($0) }) ?? true else { throw AX.Failure.refused }
        let revision = rev
        let job = Task.detached(priority: .userInitiated) {
            let input = try book.currentBytes()
            let other = try source?.currentBytes() ?? Data()
            try Task.checkCancellation()
            let edited = try SheetBook.run(request, workbook: input, source: other)
            guard !edited.bytes.isEmpty, !edited.report.changes.isEmpty else { throw WorkbookError(code: "no_changes") }
            try Task.checkCancellation()
            return (edited, MaterialFile.hash(edited.bytes))
        }
        let (edited, hash) = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        try Task.checkCancellation()
        guard revision == rev, interaction == .auto, !textOnly, confirmation == nil else { throw CancellationError() }
        let stem = String(book.url.deletingPathExtension().lastPathComponent.prefix(60))
        let file = destination(stem + L("（已填写）.xlsx", " (filled).xlsx"), reuse: false, beside: book.url)
        let items = permitted?.files ?? [book, source].compactMap { $0 }
        let plan = FileEffects(checking: items, results: [(file, hash)])
        let review = SheetReview(target: book.name, source: source?.name, key: key, destination: file,
                                 report: edited.report, proposedByModel: model)
        let count = review.report.changes.count
        let title = L("填写 \(count) 个单元格", count == 1 ? "Fill 1 cell" : "Fill \(count) cells")
        seenEnvironment()
        // A literal user instruction has no inferred values and can only create
        // a fresh file. Model proposals still need a decision bound to these bytes.
        var params = ["sha256": hash]
        if model { params["review"] = "sheet" }
        let id = propose("save", target: Target(kind: "file", ref: file.path, label: file.lastPathComponent),
                         params: params, effect: plan.goal, title: title, appId: nil, payload: edited.bytes,
                         files: plan, by: model ? "model" : "fastpath")
        if model {
            guard let prompt = confirmation, prompt.core.actionId == id else {
                stop()
                throw AX.Failure.refused
            }
            confirmation = Confirmation(title: L("将 \(count) 处建议写入副本？",
                count == 1 ? "Save 1 suggested edit in a copy?" : "Save \(count) suggested edits in a copy?"),
                detail: review.destinationCaption, items: [], action: L("保存副本", "Save copy"),
                sheet: review, core: prompt.core)
            phase = .asking
            if micLive {
                voice.say(L("将\(count)处建议写入\(book.name)的副本吗？", "\(title) in a copy of \(book.name)?"))
            }
        }
        pendingVersions[id] = Version(actionId: id, output: file, hash: hash, sheet: review)
        let step = try await settled(id)
        try Task.checkCancellation()
        guard revision == rev else { throw CancellationError() }
        phase = .working
        if step.status == .verified, !model {
            notice = Notice(text: review.summary)
        }
        return step
    }
}

extension MaterialFile {
    var format: String { url.pathExtension.lowercased() }
    var isWorkbook: Bool { format == "xlsx" }
    var isTable: Bool { format == "csv" || format == "tsv" }

    func currentBytes() throws -> Data {
        try Task.checkCancellation()
        let bytes = try Self.read(url)
        guard Self.hash(bytes) == sha256 else { throw WorkbookError(code: "changed") }
        // Decode the verified input, never the preview (which has normalized
        // line breaks, including those inside quoted cells).
        guard isTable else { return bytes }
        guard let decoded = Self.decode(bytes) else { throw WorkbookError(code: "table") }
        guard decoded.utf8.count <= 20_000_000 else { throw WorkbookError(code: "limit") }
        return Data(decoded.utf8)
    }
}

extension TaskEngine {
    /// Accept either a typed change set or a local join, never both. Exact
    /// attachment names are resolved here. The caller cannot supply paths.
    func modelSheet(_ input: [String: Any], operation: String, inspected: Set<String>, permitted: AttachmentScope, instruction: String = "") async throws -> Done {
        let title = L("填写表格", "Fill workbook")
        let invalid = Done(title: title, ok: false, text: L("请指定已添加的模板和单元格，或给出来源表与匹配列。",
            "Specify an attached workbook and either cell changes or a source and key."))
        func attachment(_ value: Any?) -> MaterialFile? {
            guard let name = value as? String else { return nil }
            guard let file = permitted.file(named: name), materials.contains(file) else { return nil }
            return file
        }
        guard let book = attachment(input["name"]), book.isWorkbook,
              Set(input.keys).isSubset(of: ["name","sheet","source","sourceSheet","changes","key"]),
              input["sheet"] == nil || input["sheet"] is String else { return invalid }
        var spec: [String:Any] = [:]
        spec["sheet"] = input["sheet"]
        var source: MaterialFile?
        let key = input["key"] as? String
        if let edits = input["changes"] as? [[String:Any]] {
            guard operation == "fill_cells", inspected.contains(book.name),
                  let sheet = input["sheet"] as? String, !sheet.isEmpty else {
                return Done(title: title, ok: false, text: L("请先读取工作簿，核对工作表名和空格位置。", "Read the workbook before proposing cells. Check the sheet name and blank addresses."))
            }
            guard (1...5000).contains(edits.count), input["source"] == nil, input["sourceSheet"] == nil, input["key"] == nil else { return invalid }
            spec["op"] = "fill"
            spec["changes"] = edits
        } else {
            guard operation == "fill_sheet", input["changes"] == nil, let key, !key.isEmpty, let other = attachment(input["source"]),
                  other.url != book.url, other.isTable || other.isWorkbook,
                  input["sourceSheet"] == nil || input["sourceSheet"] is String else { return invalid }
            source = other
            for name in [input["sheet"] as? String, input["sourceSheet"] as? String].compactMap({ $0 }) {
                guard !name.isEmpty, instruction.range(of: name, options: .caseInsensitive) != nil else { return invalid }
            }
        }
        do {
            let request: Data
            if let source, let key {
                (request, _) = try await matchRequest(key, book: book, source: source, sheet: input["sheet"] as? String,
                                                       sourceSheet: input["sourceSheet"] as? String)
            } else { request = try JSONSerialization.data(withJSONObject: spec) }
            let step = try await proposeSheet(book: book, source: source, key: key, request: request, permitted: permitted)
            guard step.status == .verified, let file = output?.lastPathComponent else {
                return Done(title: title, ok: false, text: step.note.isEmpty ? L("副本未核实。", "Copy not verified.") : step.note)
            }
            return Done(title: title, ok: true, text: L("已核实 \(file)。原件未改动。", "Verified \(file). Originals unchanged."))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Done(title: title, ok: false, text: (error as? WorkbookError)?.localizedDescription ?? invalid.text)
        }
    }
}

extension SheetReview {
    public var destinationCaption: String {
        report.sheets.count > 1 ? "\(report.sheet) · \(destination.lastPathComponent)" : destination.lastPathComponent
    }

    public var sourceCaption: String? {
        guard let source else { return nil }
        return report.sourceSheet.map { "\(source) › \($0)" } ?? source
    }

    public var summary: String {
        let n = report.changes.count
        let base = L("副本已填 \(n) 格", n == 1 ? "Copy saved · 1 cell" : "Copy saved · \(n) cells")
        var parts = report.sheets.count > 1 ? [report.sheet, base] : [base]
        let stats = report.stats
        if stats.missing > 0 {
            parts.append(L("\(stats.missing) 行未匹配", stats.missing == 1 ? "1 unmatched row" : "\(stats.missing) unmatched rows"))
        }
        if stats.blocked > 0 {
            parts.append(L("\(stats.blocked) 格已跳过", stats.blocked == 1 ? "1 skipped cell" : "\(stats.blocked) skipped cells"))
        }
        return parts.joined(separator: " · ")
    }
}
