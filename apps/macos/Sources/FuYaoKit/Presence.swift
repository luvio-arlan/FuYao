import Foundation

/// 什么时候该展开来请用户拿主意，什么时候一句话带过。
extension TaskEngine {
    /// 收小的时候说的一句话。
    public struct Remark: Equatable, Sendable {
        public let text: String
        /// 真的需要用户看一眼。
        public let loud: Bool
        /// 说多久，按字数给。
        public var stay: Double { min(9, 2.5 + Double(text.count) / 9) }
    }

    /// Exactly one response surface, independent of whether input came from
    /// speech or a keyboard. Ordinary actions never select an inspector.
    public enum ResponseSurface: Equatable, Sendable {
        case quiet, working, receipt, note, answer, search, choose, approve, share
    }

    public var surface: ResponseSurface {
        if confirmation != nil { return .approve }
        if consent != nil { return .share }
        if question != nil { return .choose }
        if !webResults.isEmpty { return .search }
        if let a = answer, !a.text.isEmpty, a.reportPosition != nil || interaction == .ask || interaction == .guide || a.text.count > 90 || a.text.contains("\n") {
            return .answer
        }
        if busy { return .working }
        if let n = notice, n.access != nil || n.needsModel || n.planLimit || n.offersSample != nil || n.text.count > 64 || n.text.contains("\n") {
            return .note
        }
        return remark == nil ? .quiet : .receipt
    }

    public var calling: Bool {
        switch surface {
        case .choose, .approve, .share, .note, .answer, .search: true
        default: false
        }
    }

    public var liveCaption: String {
        if let checkingStop { return interrupted(checkingStop).text }
        if importing { return L("正在读取文件", "Reading files") }
        if preparingReport { return L("正在整理材料", "Preparing the report") }
        if micStarting { return L("正在准备", "Getting ready") }
        if speaking { return L("正在说话", "Speaking") }
        if hearing, micLive, !transcript.isEmpty { return transcript }
        if let s = current.last(where: { $0.status == .running }) { return s.title }
        switch phase {
        case .looking where interaction == .web: return L("正在搜索", "Searching")
        case .looking where interaction == .ask: return L("正在准备回答", "Preparing an answer")
        case .looking where !materials.isEmpty: return L("正在读取文件", "Reading files")
        case .looking: return L("正在查看窗口", "Looking at the window")
        case .thinking: return L("正在思考", "Thinking")
        case .planning: return L("正在准备操作", "Preparing steps")
        case .answering: return L("正在回答", "Answering")
        case .working: return L("正在操作", "Working")
        default: return micActive ? L("正在听", "Listening") : L("扶摇", "FuYao")
        }
    }

    var verifiedSheet: SheetReview? {
        guard let version, let sheet = version.sheet,
              let action = steps.last(where: { $0.turn == turn && $0.verb == "save" }),
              action.status == .verified, action.id == version.actionId else { return nil }
        return sheet
    }

    /// Only offer a delivery for this turn, never an older successful file
    /// while a later instruction is failing or still being checked.
    public var delivery: URL? {
        guard !busy, let file = output, let version, version.output == file,
              let step = current.last(where: { $0.verb == "save" || $0.id == version.verifiedBy }),
              step.status == .verified, step.id == (version.verifiedBy ?? version.actionId) else { return nil }
        return file
    }

    /// 停下来之后的结论。中途失败过、后来绕过去做成的，不再拿出来说。
    public var remark: Remark? {
        guard !busy else { return nil }
        if answer?.outcome != .done || answer?.unverified != 0, let s = current.last(where: { $0.status == .failed || $0.status == .review }) {
            return Remark(text: s.note.isEmpty ? L("请检查「\(s.title)」", "Check \(s.title)") : L("\(s.title)：\(s.note)", "\(s.title) · \(s.note)"), loud: true)
        }
        if let n = notice { return Remark(text: n.text, loud: n.kind == .attention) }
        if let a = answer, !a.text.isEmpty { return Remark(text: a.text, loud: a.outcome == .failed || a.outcome == .partial) }
        if let file = delivery {
            return Remark(text: sheetReceipt?.summary ?? reportSummary ?? L("已保存 \(file.lastPathComponent)", "Saved \(file.lastPathComponent)"), loud: false)
        }
        return current.contains { $0.status == .verified } ? Remark(text: L("已完成", "Done"), loud: false) : nil
    }

    enum Interruption {
        case stop, takeover, decline

        var title: String {
            switch self {
            case .stop: L("已停止。", "Stopped.")
            case .takeover: L("你已接手。", "You took over.")
            case .decline: L("这一步没有执行。", "This step was cancelled.")
            }
        }
    }

    /// A stop prevents the next action. It cannot undo earlier changes, or
    /// decide the outcome of work already handed to another application.
    func interrupted(_ reason: Interruption) -> Notice {
        let pending = steps.lazy.filter { $0.status == .running }.count
        let title = reason.title
        if pending > 0 {
            let check = pending == 1 ? "Checking 1 step." : "Checking \(pending) steps."
            return Notice(text: L("\(title)正在确认 \(pending) 步的结果。", "\(title) \(check)"))
        }
        let recent = current
        if recent.contains(where: { $0.status == .review }) {
            return Notice(kind: .attention, text: L("\(title)有一步没看到结果，请看一眼。", "\(title) Check the unverified result."))
        }
        let done = recent.lazy.filter { $0.status == .verified && $0.verb != "read" }.count
        guard done > 0 else { return Notice(text: title) }
        if reason == .decline {
            let text = done == 1 ? "1 earlier step completed." : "\(done) earlier steps completed."
            return Notice(text: L("\(title)之前已完成 \(done) 步。", "\(title) \(text)"))
        }
        let text = done == 1 ? "1 step completed." : "\(done) steps completed."
        return Notice(text: L("\(title)已完成 \(done) 步。", "\(title) \(text)"))
    }

    /// Approval is a deliberate action. An empty Return in the composer never approves.
    public func approve() {
        guard let c = confirmation, Ledger.now - c.asked > 500 else { return }
        answer(true)
    }
}

#if DEBUG || FUYAO_DEV
extension TaskEngine {
    /// 走查界面用：直接摆出一种状态，不真的做事。
    public func pose(_ what: String) {
        turn += 1
        let s = what.split(separator: "|").map(String.init)
        switch s.first {
        case "run": steps.append(Step(id: "p\(turn)", turn: turn, verb: "click", title: s[1], appId: nil, status: .running))
        case "fail": answer = nil; steps.append(Step(id: "p\(turn)", turn: turn, verb: "quit_app", title: s[1], appId: nil, status: .review, note: s[2]))
        case "done": steps = []; answer = Answer(text: s[1], outcome: .done)
        default: steps = []; answer = nil
        }
    }
}
#endif
