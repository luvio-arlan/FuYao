import AppKit

/// Captured only after an accepted, matched readback. The next look can use
/// it once. A second action or a new instruction consumes it without waiting.
@MainActor
struct VerifiedTarget {
    #if DEBUG || FUYAO_DEV
    static let policy = ProcessInfo.processInfo.environment["FUYAO_WINDOW_WAIT"] == "whole" ? "whole" : "target"
    #endif

    let action: String
    let scope: CompletionScope
    private let binding: Actuator.Binding
    private let test: TargetWait

    init?(_ d: CoreCommand.Dispatch, binding: Actuator.Binding, proof: SceneAnchor, stops: Int) {
        #if DEBUG || FUYAO_DEV
        if Self.policy == "whole" { return nil }
        #endif
        guard let p = d.permit, p.anchor?.objectId == proof.objectId,
              d.target.kind == "element", binding.element != nil,
              let adapter = binding.form?.form.adapter.wait, !adapter.passiveIDs.isEmpty else { return nil }
        let result: TargetWait.Result
        if d.verb == "type", let text = d.params["text"], !text.isEmpty,
           d.params["replace"] == "true" || binding.initialValue == "" {
            result = .field(text)
        } else if d.verb == "click", binding.form?.saving == true {
            result = .draft
        } else { return nil }
        self.action = d.actionId
        self.scope = .init(task:p.taskId,revision:p.instrRev,stops:stops)
        self.binding = binding
        self.test = .init(result:result,verified:proof.sample,passiveIDs:adapter.passiveIDs)
    }

    /// A matching rectangle or label is insufficient. Require the same
    /// retained objects and clips, an unobstructed target and a fresh result.
    func stable(_ a: Scan.Shot, _ b: Scan.Shot, _ c: Scan.Shot) -> Bool {
        let window = binding.window
        guard let target = binding.element, !Task.isCancelled, !DesktopSession.unavailable,
              let sample = c.sample, LiveScene.current(sample),
              window.matches(a), window.matches(b), window.matches(c),
              a.refs.count == a.elements.count, a.refs.count == b.refs.count, b.refs.count == c.refs.count,
              a.fragments == b.fragments, b.fragments == c.fragments,
              let slot = c.refs.firstIndex(where:{ CFEqual($0,target) }) else { return false }
        func reading(_ shot: Scan.Shot) -> TargetWait.Reading {
            .init(sample:shot.sample,nodes:shot.elements,frames:shot.frames,target:slot,partial:shot.partial)
        }
        guard test.stable(reading(a),reading(b),reading(c),now:UInt64(Ledger.now)),
              a.refs.indices.allSatisfy({ i in CFEqual(a.refs[i],b.refs[i]) && CFEqual(b.refs[i],c.refs[i]) }),
              binding.sameControl(), binding.originalGeometry, !AX.protected(target),
              let form = binding.form, form.form.adapter.wait?.unobstructed(target) == true,
              form.verified() else { return false }
        if case .field(let wanted) = test.result {
            guard let actual: String = AX.attr(target,kAXValueAttribute),
                  actual.utf8.elementsEqual(wanted.utf8) else { return false }
        }
        guard let proof = binding.sample(allowValueChange:true),
              proof.sample.focusEpoch == sample.focusEpoch, LiveScene.current(sample) else { return false }
        let now = UInt64(Ledger.now)
        return now >= sample.capturedAt && now - sample.capturedAt <= 250
    }
}
