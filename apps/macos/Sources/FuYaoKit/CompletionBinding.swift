import AppKit

/// Bound from the first authorized observation. A later screen read cannot
/// silently choose a different document, row, field or receipt.
@MainActor
struct CompletionBinding {
    private let window: Actuator.Window
    private let fields: [Actuator.Binding]
    private let receipt: AXUIElement?
    private let form: BoundForm
    private let plan: FormTransaction
    private let button: Actuator.Binding?

    // Local AX contract. Never accept a web page's text, a transient toast,
    // an editable value or another process imitating this identifier.
    static let receiptID = "FuYao.savedDraftTitle"

    private static func receipt(in shot: Scan.Shot) -> AXUIElement? {
        guard shot.pid == ProcessInfo.processInfo.processIdentifier else { return nil }
        let matches = shot.elements.indices.filter { i in
            let node = shot.elements[i]
            return node.ident == receiptID && node.role == "AXStaticText" && node.shown
                && !node.edit && !node.secret && shot.refs.indices.contains(i)
        }
        guard matches.count == 1, let i = matches.first else { return nil }
        return shot.refs[i]
    }

    init?(_ goal: CompletionGoal, app: NSRunningApplication?, shot: Scan.Shot?, adapter: FormAdapter?) {
        guard let expected = goal.fields, !expected.isEmpty, let app, let shot, !shot.partial,
              let window = Actuator.Window(app), window.matches(shot),
              let form = try? BoundForm(window, adapter),
              goal.window == nil || goal.window == window.title else { return nil }
        let groups = ControlIndex(shot).matches(expected.map(\.label), fields: true)
        var bindings: [Actuator.Binding] = []
        var changes: [FormChange] = []
        var used = Set<Int>()
        for (expected, group) in zip(expected, groups) {
            guard group.count == 1, let entry = group.first, used.insert(entry.raw).inserted,
                  shot.refs.indices.contains(entry.raw) else { return nil }
            let element = shot.refs[entry.raw]
            let target = Target(kind: "element", label: entry.label, role: entry.role, appId: app.bundleIdentifier)
            guard !AX.protected(element),
                  var binding = Actuator.Binding(app, target: target, verb: "type", ref: element),
                  binding.matches(shot, raw: entry.raw, typing: true), let old = binding.initialValue,
                  let change = try? form.change(element, old: old, to: expected.text) else { return nil }
            changes.append(change)
            bindings.append(binding)
        }
        guard bindings.count == expected.count,
              let plan = FormTransaction(before: form.initial, changes: changes) else { return nil }
        self.form = form
        self.plan = plan
        if goal.kind == .draft {
            guard let (_, button) = try? form.saveButton(in: ControlIndex(shot)) else { return nil }
            self.button = button
        } else { button = nil }
        self.window = window
        fields = bindings
        receipt = goal.kind == .draft ? Self.receipt(in: shot) : nil
    }

    /// A complete proposal may only advance the original plan.
    func fence(verb: String, params: [String: String], shot: Scan.Shot?, raw: Int?) -> FormFence? {
        guard let shot, !shot.partial, window.matches(shot), let raw, shot.refs.indices.contains(raw) else { return nil }
        let element = shot.refs[raw]
        if verb == "type", let text = params["text"],
           let i = fields.firstIndex(where: { $0.element.map { CFEqual(element, $0) } == true }),
           fields[i].current(), button?.current() != false {
            let fence = FormFence(form, plan, completed: i)
            return fence.ready(element) && fence.permits(text: text, replacing: params["replace"] == "true") ? fence : nil
        }
        guard verb == "click", params.isEmpty, let button, let old = button.element, CFEqual(element, old),
              button.current(), let (_, fresh) = try? form.saveButton(in: ControlIndex(shot)),
              let live = fresh.element, CFEqual(old, live) else { return nil }
        let fence = FormFence(form, plan, completed: fields.count)
        return fence.ready(element) ? fence : nil
    }

    func read(_ goal: CompletionGoal, after proof: SceneSample? = nil) async -> CompletionGoal.Readback {
        guard window.current(), let expected = goal.fields else { return .init() }
        let shot = await Scan.capture(window.pid)
        guard !Task.isCancelled, !shot.partial, window.matches(shot), window.current() else { return .init() }
        let groups = ControlIndex(shot).matches(expected.map(\.label), fields: true)
        let values = zip(fields, groups).map { binding, group -> String? in
            guard group.count == 1, let item = group.first, shot.refs.indices.contains(item.raw),
                  let element = binding.element, CFEqual(shot.refs[item.raw], element),
                  binding.sameControl(), !AX.protected(element) else { return nil }
            return AX.attr(element, kAXValueAttribute)
        }
        let state = form.read()
        var saved: String?
        if plan.saved(state), button?.sameControl() == true, let receipt, let fresh = Self.receipt(in: shot), CFEqual(fresh, receipt),
           window.contains(receipt), let text: String = AX.attr(receipt, kAXValueAttribute),
           text.hasPrefix("已存：") {
            saved = String(text.dropFirst(3))
        }
        guard window.current() else { return .init() }
        guard plan.acceptsReadback(state,values:values,allowSave:goal.kind == .draft) else { return .init() }
        if let proof {
            guard let sample = shot.sample, LiveScene.current(sample),
                  sample.isFreshSuccessor(of:proof,now:UInt64(Ledger.now)) else { return .init() }
        }
        return .init(values: values, savedTitle: saved, noSubmission: true)
    }
}

extension Actuator {
    /// AXDocument identifies the actual selected document. A running browser
    /// or an address typed into (but not loaded from) a search box is not proof.
    static func browserDocument(_ id: String?) -> String? {
        guard let id, let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == id,
              let window = Window(app), window.current(), app.isActive else { return nil }
        return window.identity.document
    }
}
