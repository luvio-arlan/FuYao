import Foundation

/// A task has an explicit ceiling on what it may do. Typing a command in
/// question mode quotes that command, even if the offline parser recognizes it.
public enum Interaction: String, Sendable, Codable {
    case auto, ask, guide, web, form

    public var canDriveDesktop: Bool { self == .auto || self == .form }
}

#if !FUYAO_PORTABLE
extension TaskEngine {
    /// Optional host-imposed ceiling. The normal desktop interface has a
    /// single composer and resolves a new scope for each utterance.
    public func selectMode(_ mode: Interaction) {
        scopeLock = mode == .auto ? nil : mode
        enter(mode)
    }

    func enter(_ mode: Interaction) {
        guard mode != interaction else { return }
        rememberTurn()
        refreshModel()
        endWalk()
        clearNumbers()
        onClear()
        webResults = []
        (interaction, textOnly, question, recalled, answer, notice, route) = (mode, false, nil, nil, nil, nil, .none)
    }

    /// A choice proposed by the model is data, never a new local instruction.
    public func answerOption(_ index: Int, questionID: UUID? = nil, source: String = "keyboard") {
        guard let q = question, questionID == nil || q.id == questionID else { return }
        guard index >= 1, index <= q.options.count else {
            notice = Notice(kind: .ask, text: L("请选择 1 到 \(q.options.count) 之间的编号。", "Choose a number from 1 to \(q.options.count)."))
            return
        }
        if localReply != nil { return selectLocalItem(q.options[index - 1]) }
        continueAnswer(q.options[index - 1], source: source)
    }

    func continueAnswer(_ value: String, source: String) {
        guard localReply == nil else { return }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let continuingGoal = question?.requiresReadback == true
        let previous = pilot
        previous?.cancel()
        voice.hush()
        clearNumbers()
        onClear()
        begin(text, source: source)
        (answer, question, recalled, route, notice) = (nil, nil, nil, .none, nil)
        transcript = text
        phase = .looking
        pilot = Task { [weak self] in
            await previous?.value
            await self?.drive(text, spoken: source == "voice", allowRecall: false, continuingGoal: continuingGoal)
        }
    }
}
#endif
