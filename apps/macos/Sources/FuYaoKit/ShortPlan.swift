import Foundation

/// The unit of planning is a complete model response. A tool call cannot
/// create another action budget by sharing the response with a parallel call.
enum ShortPlan {
    enum Issue: String, Error {
        case length, parallel, malformed, mixed, changed, dependency

        var request: String {
            let message: String = switch self {
            case .changed: L("页面已经换了或内容有变，旧计划的后续步骤已丢弃。", "The window changed. Remaining steps were discarded.")
            case .dependency: L("后续步骤需要根据新画面判断，没有继续。", "Remaining steps need a new observation.")
            case .length: L("步骤太多，本批没有执行。", "Too many steps. Nothing in this batch was executed.")
            default: L("操作需要单独提供，本批没有执行。", "Provide one action batch on its own. No actions from this batch ran.")
            }
            return message + L("请根据现在的情况只给下一步，不要重复已做的事。", " Give only the next step for the current state. Do not repeat completed actions.")
        }
    }

    private static let controls: Set<String> = [
        "open_app", "quit_app", "open_url", "click", "drag", "type", "key",
        "scroll", "menu", "window", "point", "wait"
    ]

    static func issue(_ calls: [[String: Any]], single: Bool) -> Issue? {
        guard calls.contains(where: { $0["name"] as? String == "act" }) else {
            if single && !calls.allSatisfy({ ["look", "finish", "ask"].contains($0["name"] as? String) }) {
                return .mixed
            }
            return nil
        }
        guard calls.count == 1 else { return .parallel }
        guard let input = calls[0]["input"] as? [String: Any],
              let steps = input["steps"] as? [[String: Any]], !steps.isEmpty else { return .malformed }
        guard steps.count <= (single ? 1 : 48) else { return .length }
        var drawing = false, desktop = false
        for step in steps {
            guard let verb = step["do"] as? String else { return .malformed }
            if verb == "draw" || verb == "erase" { drawing = true }
            else if controls.contains(verb) { desktop = true }
            else { return .malformed }
        }
        if drawing && desktop { return .mixed }
        return desktop && steps.count > 3 ? .length : nil
    }
}

/// This filter only decides whether it is worth reading again. Only the
/// independently bound goal can determine the outcome of that read.
enum PlanFinish: String, Sendable {
    case model, local

    static var configured: Self {
        #if DEBUG || FUYAO_DEV
        if ProcessInfo.processInfo.environment["FUYAO_PLAN_FINISH"] == "model" { return .model }
        #endif
        return .local
    }

    func considers(_ goal: CompletionGoal, actions: [String]) -> Bool {
        guard self == .local, !actions.isEmpty, let fields = goal.fields, !fields.isEmpty else { return false }
        switch goal.kind {
        case .draft:
            return fields.count == 1 && (actions == ["type","click"] || actions == ["click"])
        case .fields:
            return actions.count <= fields.count && actions.allSatisfy { $0 == "type" }
        default:
            return false
        }
    }
}

extension SceneSample {
    func isFreshSuccessor(of receipt: SceneSample, now: UInt64) -> Bool {
        valid && receipt.valid && receipt.frameId < frameId && receipt.capturedAt <= capturedAt
            && now >= capturedAt && now - capturedAt <= 250 && instance == receipt.instance
            && windowId == receipt.windowId && focusEpoch == receipt.focusEpoch
    }
}

/// Given a verified step and two snapshots, can the next target still be
/// interpreted under the original instruction? This never certifies success.
/// Object equality, access and the actual input gate remain host checks.
struct PlanTransition {
    enum Change {
        case focus
        case value(String)
        case row
    }

    var source: TargetWait.Reading
    var receipt: SceneSample
    let change: Change
    let passiveIDs: Set<String>

    func accepts(_ live: TargetWait.Reading, now: UInt64) -> Bool {
        guard let a = source.sample, let z = live.sample,
              a.valid, z.isFreshSuccessor(of:receipt,now:now),
              a.frameId < receipt.frameId, a.capturedAt <= receipt.capturedAt,
              a.instance == receipt.instance, a.windowId == receipt.windowId,
              // The operation can account for at most one focus change. A
              // detour and return is a different interaction, even on one window.
              a.focusEpoch <= receipt.focusEpoch, receipt.focusEpoch - a.focusEpoch <= 1,
              !source.partial, !live.partial, (2...1000).contains(source.nodes.count),
              source.nodes.count == live.nodes.count, source.frames == live.frames,
              source.frames.count == source.nodes.count, source.frames[0].isUsable,
              source.nodes[0].role == "AXWindow", source.nodes[0].parent == nil else { return false }

        let previous = source.target, next = live.target
        for i in [previous, next] {
            guard i > 0, source.nodes.indices.contains(i) else { return false }
            let node = source.nodes[i], frame = source.frames[i]
            guard node.enabled, node.shown, !node.secret, frame.isUsable,
                  source.frames[0].contains(frame) else { return false }
        }
        let changed = source.nodes[previous]
        switch change {
        case .focus, .value:
            guard changed.edit, live.nodes[previous].focused else { return false }
        case .row:
            guard changed.role == "AXRow" else { return false }
        }

        var counters = 0
        for i in source.nodes.indices {
            var expected = source.nodes[i]
            let actual = live.nodes[i]
            if i != 0 {
                guard let parent = expected.parent, (0..<i).contains(parent) else { return false }
            }
            switch expected.role {
            case "AXDialog", "AXSheet", "AXMenu", "AXPopover", "AXAlert", "AXBusyIndicator", "AXVisualText":
                return false
            default: break
            }
            if i == previous, case .value(let value) = change { expected.value = value }
            if actual.focused {
                if case .row = change {
                    // Native tables may focus the table itself when selecting a row.
                    guard i == previous || i == changed.parent && expected.role == "AXTable" else { return false }
                } else if i != previous { return false }
            }
            expected.focused = actual.focused
            if TargetWait.equal(expected,actual) { continue }
            let frame = live.frames[i]
            guard i != previous, i != next, counters < 4,
                  !frame.intersects(live.frames[previous].insetBy(dx:-16,dy:-16)),
                  !frame.intersects(live.frames[next].insetBy(dx:-16,dy:-16)),
                  frame.isUsable, live.frames[0].contains(frame),
                  expected.role == "AXStaticText", expected.parent == 0,
                  !expected.edit, !expected.press, !source.nodes[i].focused, !expected.secret, expected.shown,
                  !expected.ident.isEmpty, passiveIDs.contains(expected.ident),
                  source.nodes.lazy.filter({ $0.ident == expected.ident }).prefix(2).count == 1,
                  let old = TargetWait.counter(expected.value), let new = TargetWait.counter(actual.value),
                  new > old else { return false }
            if expected.label == expected.value { expected.label = actual.value }
            expected.value = actual.value
            guard TargetWait.equal(expected,actual) else { return false }
            counters += 1
        }
        return true
    }
}
