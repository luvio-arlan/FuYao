import Foundation

extension TaskEngine {
    /// Ask, even for a single plausible column. Overlap is evidence that two
    /// columns *can* be joined. Only the user knows which identity to use.
    func chooseKey(book: MaterialFile, source: MaterialFile, spec: [String: String]) async throws -> String {
        guard interaction == .auto, !textOnly, materials.contains(book), materials.contains(source),
              let sheet = spec["sheet"], spec["op"] == "keys" else { throw AX.Failure.refused }
        let revision = rev
        let job = Task.detached(priority: .userInitiated) {
            let input = try book.currentBytes()
            let other = try source.currentBytes()
            try Task.checkCancellation()
            let request = try JSONSerialization.data(withJSONObject: spec)
            let checked = try SheetBook.run(request, workbook: input, source: other)
            try Task.checkCancellation()
            let report = checked.report
            guard checked.bytes.isEmpty, report.text.isEmpty, report.changes.isEmpty,
                  report.sheet == sheet, report.sourceSheet == spec["sourceSheet"],
                  let keys = report.keys else { throw WorkbookError(code: "verification") }
            return keys
        }
        let keys = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        try Task.checkCancellation()
        guard revision == rev, interaction == .auto, materials.contains(book), materials.contains(source) else {
            throw CancellationError()
        }
        guard !keys.isEmpty else {
            throw Brain.Refusal(text: L("找不到能一一对应的列。请检查两份表的编号是否重复或不一致。",
                                        "No shared column has unique, matching values. Check both tables for missing or duplicate IDs."))
        }
        ledger.log("sheet_key_candidates", ["count": keys.count])
        let prompt = keys.count == 1
            ? L("按「\(keys[0])」对齐两份表？", "Match on “\(keys[0])”?")
            : L("按哪一列对齐？", "Which column should I match on?")
        return try await chooseLocalItem(prompt, names: keys)
    }
}
