import AppKit

/// A non-action from the core. It deliberately has no place to store text
/// proposed by the model. A reply belongs to one control in one observation.
struct ControlClarification: Error, Sendable, Equatable {
    enum Reason: String { case target, field, value, unavailable, excluded }
    struct Choice: Equatable, Sendable {
        let raw: Int
        let context: String
    }
    let reason: Reason
    let action: String
    let choices: [Choice]

    init(_ reply: [String: Any]) {
        action = reply["action"] as? String ?? ""
        let items = reply["choices"] as? [[String: Any]] ?? []
        let choices = items.compactMap { item -> Choice? in
            guard let raw = item["raw"] as? Int, raw >= 0 else { return nil }
            return Choice(raw: raw, context: String((item["context"] as? String ?? "").prefix(48)))
        }
        let reason = Reason(rawValue: reply["reason"] as? String ?? "") ?? .unavailable
        let wellFormed = items.count == choices.count && Set(choices.map(\.raw)).count == items.count
            && ["type", "click", "point"].contains(action)
            && (reason != .target || choices.count > 1)
            && (reason != .value || (action == "type" && choices.count == 1))
        self.reason = wellFormed ? reason : .unavailable
        self.choices = wellFormed ? choices : []
    }
}

extension TaskEngine {
    /// Stop the model turn before we ask anything. An answer must not
    /// trigger another model request, a habit update or a queued action.
    func resolveControl(_ issue: ControlClarification, spoken: Bool) async {
        let observation = seenShot
        talking = false
        seenShot = nil
        answer = nil
        nextImage = nil
        _ = try? brain.call("clear")
        guard !Task.isCancelled else { return }
        ledger.log("control_clarification", ["reason": issue.reason.rawValue, "choices": issue.choices.count])
        do {
            guard !textOnly, interaction == .auto || (interaction == .form && issue.action == "type") || (interaction == .guide && issue.action == "point") else {
                throw AX.Failure.refused
            }
            guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
            guard let app = actuator.workingApp, let window = Actuator.Window(app),
                  let shot = observation, window.matches(shot) else { throw AX.Failure.changed }
            let original = ControlIndex(shot)
            switch issue.reason {
            case .target:
                let entries = Dictionary(uniqueKeysWithValues: original.items.map { ($0.raw, $0) })
                let items = issue.choices.compactMap { choice -> ControlGuide.Item? in
                    guard let entry = entries[choice.raw], entry.actionable || issue.action == "point",
                          shot.refs.indices.contains(entry.raw) else { return nil }
                    var item = original.guideItem(entry)
                    item.context = choice.context
                    return item
                }
                guard items.count > 1, window.current() else { throw AX.Failure.changed }
                if issue.action == "point" { interaction = .guide }
                if issue.action == "type" { interaction = .form }
                let selection: ControlGuide.Selection = issue.action == "type" ? .collectValue : (interaction == .guide ? .point : .activate)
                try showNumbers(items, in: window, selection: selection)
                let text: String
                if issue.action == "type" {
                    text = L("填哪一栏？请说编号。", "Which field? Say its number.")
                } else if interaction == .guide {
                    text = L("请说编号，我会指给你看。", "Say a number and I’ll point to it.")
                } else {
                    text = L("要点哪一个？请说编号。", "Which one should I click? Say a number.")
                }
                notice = Notice(kind: .ask, text: text)
            case .value:
                guard let raw = issue.choices.first?.raw else { throw AX.Failure.changed }
                try await requestAndFill(raw, original: original, window: window)
            case .field:
                let fields = original.items.filter(\.editable)
                if !fields.isEmpty, window.current() {
                    interaction = .form
                    try showNumbers(fields.map(original.guideItem), in: window, selection: .collectValue)
                    notice = Notice(kind: .ask, text: L("没找到这栏。要填哪一栏？请说编号。", "No match. Say the number of the field to fill."))
                } else {
                    notice = Notice(kind: .attention, text: L("找不到你指定的栏位。", "I couldn’t find the requested field."))
                }
            case .excluded:
                notice = Notice(kind: .attention, text: L("已按你的要求跳过这一步。", "Skipped this step as requested."))
            case .unavailable:
                throw AX.Failure.changed
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { notice = Notice(kind: .attention, text: error.localizedDescription) }
        }
        if !Task.isCancelled, spoken, micLive, Prefs.shared.speaks, let notice { voice.say(notice.text, requested: true) }
    }

    func requestAndFill(_ raw: Int, original: ControlIndex, window: Actuator.Window) async throws {
        guard !original.shot.partial, original.shot.refs.indices.contains(raw),
              let entry = original.items.first(where: { $0.raw == raw }), entry.editable,
              !entry.label.isEmpty, !AX.sensitiveName(entry.label) else { throw AX.Failure.changed }
        let item = original.guideItem(entry)
        guard let element = item.element, window.current(), window.contains(element), !AX.protected(element),
              let old: String = AX.attr(element, kAXValueAttribute),
              old.trimmingCharacters(in: .whitespacesAndNewlines) == original.shot.elements[raw].value else {
            throw AX.Failure.changed
        }
        let label = String(entry.label.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(52))
        let question = old.isEmpty
            ? L("「\(label)」填什么？", "What goes in “\(label)”?")
            : L("「\(label)」已有内容，要替换成什么？", "What should replace the value in “\(label)”?")
        let value = try await requestLocalValue(question)
        try Task.checkCancellation()
        guard actuator.workingApp == window.app, window.current() else { throw AX.Failure.changed }
        let fresh = try await index(window)
        guard !fresh.shot.partial, let live = item.resolve(in: fresh), live.editable,
              window.contains(element), !AX.protected(element), AX.attr(element, kAXValueAttribute) as String? == old
        else { throw AX.Failure.changed }
        phase = .working
        let target = Target(kind: "element", ref: "local-\(live.raw)", label: live.label, role: live.role, appId: window.app.bundleIdentifier)
        guard var binding = Actuator.Binding(window.app, target: target, verb: "type", ref: element),
              binding.matches(original.shot, raw: raw, typing: true),
              binding.matches(fresh.shot, raw: live.raw, typing: true) else { throw AX.Failure.changed }
        seen(target)
        let id = propose("type", target: target, params: ["text":value, "replace":"true"],
                         effect: EffectID.equals([("text:\(live.raw)", "present")]),
                         title: L("填写「\(label)」", "Fill \(label)"), appId: target.appId, observed: binding)
        let result = try await settled(id)
        guard result.status == .verified else {
            notice = Notice(kind: .attention, text: L("未核实填写结果，请检查。", "I couldn’t verify that field. Please check it."))
            return
        }
        lastForm = FormReceipt(turn: turn, pid: window.pid, ids: [id])
        notice = Notice(text: L("已核对「\(label)」，尚未提交。", "Checked \(label). Nothing submitted."))
    }
}
