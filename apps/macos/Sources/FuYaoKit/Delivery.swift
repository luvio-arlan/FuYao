import Foundation

extension Guide {
    var isDeliveryAction: Bool {
        switch self {
        case .openCopy, .revealCopy, .undoCopy, .showDetails, .hideDetails, .showGaps, .nextEdits, .previousEdits: true
        default: false
        }
    }
}

/// The receipt keeps its identity across follow-up commands. No file URL
/// comes from a transcript or a model. A model can't invoke these commands.
extension TaskEngine {
    public func cancelDelivery() {
        deliveryTask?.cancel()
        deliveryTask = nil
    }

    /// A duplicate result may verify the same bytes without a second save.
    /// Keep the undo affordance tied to the write that created those bytes.
    public var undoStep: String? {
        if let step = current.last(where: \.undoable) { return step.id }
        guard delivery != nil, let version, version.verifiedBy != nil,
              steps.last(where: { $0.id == version.actionId })?.undoable == true else { return nil }
        return version.actionId
    }

    public func openSource(_ input: MaterialFile) {
        guard !busy, interaction == .auto, confirmation == nil, consent == nil, question == nil,
              let version, let result = delivery, reportFiles.contains(input), input.url.isFileURL else { return }
        let expected = input.sha256, file = input.url, step = version.actionId
        // Never run an extensionless executable when inspecting a source.
        let reveal = !["md","markdown","txt","text","csv","tsv","xlsx","pdf","doc","docx","rtf","log"].contains(file.pathExtension.lowercased())
        cancelDelivery()
        deliveryTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let check = Task.detached(priority: .userInitiated) { MaterialFile.hashOnDisk(file.path) }
            let hash = await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.deliveryTask = nil
            guard self.version?.actionId == step, self.delivery == result, self.reportFiles.contains(input),
                  self.consent == nil, self.confirmation == nil, self.question == nil else { return }
            guard hash == expected else {
                return self.reportDeliveryProblem(L("原件已修改或移走，没有打开。", "The source changed or moved. It wasn’t opened."), false)
            }
            guard self.presentFile(file, reveal) else {
                return self.reportDeliveryProblem(L("无法打开原件。", "Couldn’t open the source file."), false)
            }
        }
    }

    public func openDelivery(reveal: Bool = false) {
        handleDelivery(reveal ? .revealCopy : .openCopy, spoken: false)
    }

    func handleDelivery(_ action: Guide, spoken: Bool) {
        guard action.isDeliveryAction, question == nil, consent == nil else { return }
        if action == .hideDetails { onGuide(action); return }
        if let sheet = confirmation?.sheet, action.browsesReview {
            browse(action, sheet, spoken)
            return
        }
        guard !busy, confirmation == nil else { return }
        if action.browsesReview, let sheet = sheetReceipt, delivery != nil {
            browse(action, sheet, spoken)
            return
        }
        guard interaction == .auto, let file = delivery, let version,
              version.output == file, file.isFileURL, ["xlsx", "docx", "txt", "md", "csv"].contains(file.pathExtension.lowercased()) else {
            return reportDeliveryProblem(L("这一步没有生成可用的文件。", "This step didn’t produce a file."), spoken)
        }
        switch action {
        case .showDetails:
            guard sheetReceipt != nil || result != .none else {
                return reportDeliveryProblem(L("这份文件没有填写明细。", "No change list is available for this file."), spoken)
            }
            onGuide(.showDetails)
        case .undoCopy:
            undo(version.actionId)
        case .openCopy, .revealCopy:
            cancelDelivery()
            let step = version.actionId, expected = version.hash
            deliveryTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let work = Task.detached(priority: .userInitiated) { MaterialFile.hashOnDisk(file.path) }
                let hash = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard let self, !Task.isCancelled else { return }
                self.deliveryTask = nil
                guard self.delivery == file, self.version?.actionId == step,
                      self.consent == nil, self.confirmation == nil, self.question == nil else { return }
                guard hash == expected else {
                    return self.reportDeliveryProblem(L("副本已更改或移走，没有打开。", "The copy changed or moved. It wasn’t opened."), spoken)
                }
                guard self.presentFile(file, action == .revealCopy) else {
                    return self.reportDeliveryProblem(L("无法打开副本。可以说“在访达中显示副本”。",
                                                        "Couldn’t open the copy. Say “Show the copy in Finder”."), spoken)
                }
                self.ledger.log("delivery_opened", ["action_id": step, "finder": action == .revealCopy])
            }
        default: break
        }
    }

    private func browse(_ action: Guide, _ sheet: SheetReview, _ spoken: Bool) {
        onGuide(action)
        if spoken, micLive, Prefs.shared.speaks, action == .showGaps {
            voice.say(sheet.report.stats.spokenGaps, requested: true)
        }
    }

    private func reportDeliveryProblem(_ line: String, _ spoken: Bool) {
        notice = Notice(kind: .attention, text: line)
        if spoken && micLive { voice.say(line) }
    }
}

private extension Guide {
    var browsesReview: Bool {
        switch self {
        case .showDetails, .showGaps, .previousEdits, .nextEdits: true
        default: false
        }
    }
}

extension SheetReport.Stats {
    public var gapCount: Int { missing + unused + kept + blocked }

    /// Locations refer to the worksheet as seen in the editor. Identifiers
    /// and content stay in the source documents. The UI shows bounded samples.
    public var locations: [(label: String, sample: String)] {
        var rows = [(String, String)]()
        func add(_ label: String, _ count: Int, _ sample: [String]) {
            guard count > 0 else { return }
            let values = sample.isEmpty ? "—" : sample.joined(separator: L("、", ", ")) + (sample.count < count ? "…" : "")
            rows.append(("\(label) · \(count)", values))
        }
        add(L("模板未匹配行", "Unmatched template rows"), missing, (missingRows ?? []).map(String.init))
        add(L("来源未用行", "Unused source rows"), unused, (unusedRows ?? []).map(String.init))
        add(L("保留已有值", "Values preserved"), kept, preservedCells ?? [])
        add(L("跳过单元格", "Skipped cells"), blocked, skippedCells ?? [])
        return rows
    }

    var spokenGaps: String {
        let lines = locations.map { row in
            let clipped = row.sample.count > 60 ? String(row.sample.prefix(60)) + "…" : row.sample
            return "\(row.label)  \(clipped)"
        }
        return lines.isEmpty ? L("没有跳过的项目。", "Nothing was skipped.") : lines.joined(separator: L("。", ". "))
    }
}
