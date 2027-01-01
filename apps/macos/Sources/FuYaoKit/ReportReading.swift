import Foundation

/// A read-only cursor over one verified artifact. Excerpts are returned as
/// literal content. No label, filename or task text re-enters the router.
struct ReportReading {
    typealias Movement = TaskEngine.ReportMovement
    struct Entry {
        let description: String
        let refs: [SourceRef]
    }
    let versionID: String
    let entries: [Entry]
    var position = 0

    init?(_ result: TaskEngine.Result, versionID: String, gapsOnly: Bool) {
        self.versionID = versionID
        switch result {
        case .none: return nil
        case .todos(let list):
            entries = list.groups.flatMap { group in
                group.items.compactMap { item -> Entry? in
                    if gapsOnly && item.owner != nil && item.due != nil { return nil }
                    let owner = item.owner ?? L("负责人待定", "Unassigned")
                    let due = item.due ?? L("截止日期待定", "No due date")
                    let text = [item.text, owner, due].joined(separator: " · ")
                    return Entry(description: text, refs: [item.source])
                }
            }
        case .quotes(let table):
            entries = table.rows.compactMap { row -> Entry? in
                let cells = zip(table.columns, row.cells)
                let missing = cells.filter { $0.1.state == .pending }
                if gapsOnly && missing.isEmpty { return nil }
                let facts = gapsOnly ? missing : Array(cells)
                let unit = row.currency.map { " (\($0))" } ?? ""
                let text = facts.prefix(10).map { column, cell in "\(column.label) \(cell.text)" }
                let extra = facts.count > 10 ? L(" · 另有 \(facts.count - 10) 项，详见表格", " · \(facts.count - 10) more in the sheet") : ""
                let refs = facts.filter { $0.1.state != .derived }.flatMap { $0.1.refs }
                return Entry(description: row.supplier + unit + " — " + text.joined(separator: " · ") + extra,
                             refs: refs.isEmpty ? facts.flatMap { $0.1.refs } : refs)
            }
        }
        if entries.isEmpty { return nil }
    }

    mutating func move(_ command: Movement, files: [MaterialFile]) -> String {
        switch command {
        case .previous:
            guard position > 0 else { return L("已经是第一条了。", "This is the first item.") }
            position -= 1
        case .next:
            guard position + 1 < entries.count else { return L("已经是最后一条了。", "This is the last item.") }
            position += 1
        case .source:
            let refs = entries[position].refs
            var visited = Set<SourceRef>()
            var lines: [String] = []
            for ref in refs where visited.insert(ref).inserted {
                if let file = ref.file {
                    guard files.indices.contains(file) else { continue }
                    let n = files[file].referenceName
                    let place = L("\(n) 第 \(ref.line + 1) 行", "\(n) · line \(ref.line + 1)")
                    lines.append("\(place)\n\(ref.excerpt.prefix(320))")
                } else {
                    lines.append(L("你补充的数值 · \(ref.excerpt)", "Provided by you · \(ref.excerpt)"))
                }
                if lines.count == 4 { break }
            }
            if lines.isEmpty { return L("原文没有列出这项。", "This item isn’t specified in the original.") }
            if Set(refs).count > lines.count { lines.append(L("其余出处在明细中。", "More sources in Details.")) }
            return lines.joined(separator: "\n")
        case .again: break
        }
        let count = L("第 \(position + 1) 条，共 \(entries.count) 条", "\(position + 1) of \(entries.count)")
        return count + "\n" + entries[position].description
    }
}

extension TaskEngine {
    public enum ReportMovement { case previous, next, again, source }

    public struct ReportPosition: Equatable, Sendable {
        public let index: Int
        public let count: Int
        public let source: Bool
        public let versionID: String
    }

    /// The caption stays small even when a name or meeting title is long.
    public var reportCaption: (primary: String, detail: String?)? {
        switch result {
        case .none: return nil
        case .todos(let list):
            let count = L("\(list.total) 条待办", list.total == 1 ? "1 task" : "\(list.total) tasks")
            if list.pending > 0 {
                return (count, L("\(list.pending) 条信息待补", "\(list.pending) missing details"))
            }
            return (list.headline, nil)
        case .quotes(let table):
            let total = table.rows.count
            let count = L("\(total) 份报价", total == 1 ? "1 quote" : "\(total) quotes")
            let headline: String
            if table.headline.count <= 36 {
                headline = table.headline
            } else if table.lens.sort != .unitPrice {
                let ranked = table.rows.filter { $0.rank != nil }
                let winner = table.lens.descending ? ranked.last : ranked.first
                if let row = winner, let cell = row.cells.first(where: { $0.key == table.sortedBy }),
                   cell.state != .pending {
                    let tied = ranked.filter { $0.rank == row.rank }.count
                    let amount = (row.currency.map { $0 + " " } ?? "") + cell.text
                    let name = tied == 1 ? row.short : L("\(tied) 家并列", "\(tied) tied")
                    let brief = name + " · " + amount
                    headline = brief.count <= 36 ? brief : count + " · " + amount
                } else { headline = count }
            } else { headline = count }
            if table.pending > 0 {
                return (headline, L("\(table.pending) 份待确认", "\(table.pending) pending"))
            }
            return (headline, nil)
        }
    }

    var reportSummary: String? {
        guard let caption = reportCaption else { return nil }
        return [caption.primary,caption.detail].compactMap { $0 }.joined(separator: " · ")
    }

    func announceReportIfReady() {
        guard spokenReportTurn == turn, !busy, delivery != nil, !current.contains(where: { $0.status != .verified }),
              let summary = reportSummary else { return }
        spokenReportTurn = nil
        if micLive && Prefs.shared.speaks { voice.say(summary, requested: true) }
    }

    /// Related questions use the exact values behind the current receipt.
    /// A new command, reset or file change releases the cursor.
    func answerFromReport(_ text: String, spoken: Bool) -> Bool {
        guard scopeLock == nil, !textOnly, interaction == .auto,
              !busy, consent == nil, confirmation == nil, question == nil,
              delivery != nil, let version, version.office?.matches(materials) == true,
              text.utf8.count <= 256, result != .none else { return false }
        let term = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        var line: String
        var explicit = false
        var move: ReportReading.Movement?
        switch term {
        case "读出结果", "朗读结果", "读一下结果", "读出待办", "读出报价", "念一下待办",
             "read the report", "read the result", "read the results", "read the tasks", "read the quotes",
             "哪些报价缺信息", "还有什么没填", "还有什么要确认", "哪些待办不完整", "读出缺项", "读出遗漏",
             "show missing details", "what's missing", "what’s missing", "which quotes are incomplete", "show gaps", "read the gaps":
            let gaps = ["缺", "没填", "要确认", "不完整", "遗漏", "missing", "incomplete", "gaps"].contains(where: term.contains)
            reportReading = ReportReading(result, versionID: version.actionId, gapsOnly: gaps)
            explicit = term.hasPrefix("read") || term.contains("读") || term.contains("念")
            if reportReading == nil {
                line = L("没有找到待补项。", "There are no missing details.")
            } else {
                move = .again
                line = ""
            }
        case "谁最便宜", "哪家最便宜", "哪个供应商最便宜", "谁的报价最低", "最低价是多少",
             "which supplier is cheapest", "which quote is lowest", "who is cheapest", "what's the lowest price":
            guard case .quotes(let table) = result else { return false }
            reportReading = nil
            line = [table.headline, table.detail.isEmpty ? table.notes.first ?? "" : table.detail].filter { !$0.isEmpty }.joined(separator: "\n")
        case "哪条最早到期", "最早的截止日期是什么", "什么最先到期", "先做哪件事", "什么最早到期",
             "what's due first", "what’s due first", "what is due first", "what's due next", "which task is due first":
            guard case .todos(let list) = result else { return false }
            reportReading = nil
            line = list.detail.isEmpty ? L("没有找到明确的截止日期。", "No definite due dates were found.") : list.detail
        default:
            guard reportReading?.versionID == version.actionId else { return false }
            line = ""
            switch term {
            case "下一条", "下一项", "下一个", "下一个待办", "下一份报价", "next", "next item", "next task", "next quote": move = .next
            case "上一条", "上一项", "上一个", "上一个待办", "previous", "previous item", "previous task", "previous quote": move = .previous
            case "再读一遍", "再说一遍", "重复这一条", "repeat that", "repeat", "read that again": move = .again
            case "出处", "读出处", "出处在哪", "哪里写的", "从哪里来的", "读出原文", "source", "read the source",
                 "where did that come from", "show source", "show the source", "what's the source": move = .source
            case "结束朗读", "停止朗读", "别读了", "stop reading", "end reading":
                reportReading = nil
                answer = nil
                reading = nil
                notice = Notice(text: L("已停止朗读。", "Stopped reading."))
                return true
            default: return false
            }
        }
        if let move {
            return reportStep(move, spoken: spoken, explicit: explicit)
        }
        return showReportText(line, spoken: spoken, explicit: explicit)
    }

    public func moveReport(_ action: ReportMovement, at position: ReportPosition) {
        guard position == answer?.reportPosition, position.versionID == version?.actionId,
              reportReading?.position == position.index, reportReading?.versionID == position.versionID,
              interaction == .auto, !textOnly, delivery != nil, !busy,
              confirmation == nil, question == nil, consent == nil else { return }
        voice.hush()
        _ = reportStep(action, spoken: micLive, explicit: false)
    }

    private func reportStep(_ move: ReportMovement, spoken: Bool, explicit: Bool) -> Bool {
        guard let line = reportReading?.move(move, files: reportFiles), let cursor = reportReading else { return false }
        let position = ReportPosition(index: cursor.position, count: cursor.entries.count, source: move == .source, versionID: cursor.versionID)
        return showReportText(line, spoken: spoken, explicit: explicit, position: position)
    }

    private func showReportText(_ text: String, spoken: Bool, explicit: Bool, position: ReportPosition? = nil) -> Bool {
        guard !text.isEmpty else { return false }
        var line = text
        if line.count > 2400 {
            line = String(line.prefix(2320)) + L("…完整内容在文件中。", "… Full text is in the file.")
        }
        reading = nil
        onGuide(.hideDetails)
        route = .local
        notice = nil
        var response = Answer(text: line, outcome: .done)
        response.reportPosition = position
        response.reportAnswer = true
        answer = response
        ledger.log("report_inspected")
        if explicit || spoken && micLive && Prefs.shared.speaks {
            voice.say(line, requested: true)
        }
        return true
    }
}
