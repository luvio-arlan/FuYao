import AppKit

extension Parsed.Command {
    var usesGuide: Bool {
        switch self {
        case .pick, .guide(.previousPage), .guide(.nextPage), .guide(.readNumbers), .guide(.readMoreNumbers): true
        default: false
        }
    }

    fileprivate var needsIndex: Bool {
        switch self {
        case .guide, .pick, .point, .click, .atRow, .tableRow, .fill, .requestField, .mergeSheet: true
        default: false
        }
    }
}

/// Retain just the displayed targets, never a screenshot or a field's value.
@MainActor
struct ControlGuide {
    struct Item {
        let title: String
        let rect: CGRect
        let field: Bool
        let element: AXUIElement?
        let word: WindowWords.Word?
        var context = ""
        var role = ""
        var record: Int?
    }

    static let pageSize = 24
    let identity = UUID()
    var readThrough = 0
    let window: Actuator.Window
    let items: [Item]
    var sample: SceneSample?
    enum Selection { case activate, point, collectValue }
    var selection: Selection = .activate
    var start = 0
    var page: [Item] { Array(items.dropFirst(start).prefix(Self.pageSize)) }
}

extension TaskEngine {
    func parseTurn(_ text: String) -> Parsed {
        numberChoice(text) ?? Skills.parse(text, context)
    }

    func numberChoice(_ text: String) -> Parsed? {
        if !numbers.isEmpty || question != nil {
            let token = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "。.!！")))
            let n = token.hasPrefix("第") ? String(token.dropFirst()) : token.lowercased().hasPrefix("number ") ? String(token.dropFirst(7)) : token
            if let c = Skills.parse("click number " + n, .init()).commands.first, case .pick = c {
                return Parsed(commands: [c], unresolved: [])
            }
        }
        return nil
    }

    public func clearNumbers() {
        guideTimeout?.cancel()
        guideTimeout = nil
        guideState = nil
        if !numbers.isEmpty { numbers = []; onNumbers([]) }
    }

    public func chooseMarker(_ marker: ControlMarker) {
        guard let session = marker.session, session == guideState?.identity, numbers.contains(marker) else { return }
        chooseNumber(marker.id)
    }

    public func chooseNumber(_ number: Int) { submit("click number \(number)") }

    /// A direct utterance never goes to a model. A model and a voice command
    /// nevertheless pass through exactly the same gate, actuator and verification.
    func startDirect(_ p: Parsed, after previous: Task<Void, Never>?, spoken: Bool, afterClick: Bool = false, reviewDraft: Bool = false, form: FormPlan? = nil) -> Bool {
        guard p.commands.contains(where: \.needsIndex) else { return false }
        if p.commands.count == 1, case .guide(let mode) = p.commands[0] {
            switch mode {
            case .openCopy, .revealCopy, .showDetails, .hideDetails, .undoCopy, .showGaps, .nextEdits, .previousEdits:
                handleDelivery(mode, spoken: spoken); return true
            case .chooseFiles, .selectedFiles, .listFiles, .detachLast, .detachAll:
                manageAttachments(mode, spoken: spoken)
                claim()
                return true
            case .checkCells:
                let text = WorkbookError(code: "address").localizedDescription
                notice = Notice(kind: .attention, text: text)
                if spoken && micLive { voice.say(text) }
                claim()
                return true
            case .modelInfo, .commandsOnly, .useLocalModel:
                let status = models.localCommand(mode)
                notice = Notice(kind: status.needsSetup ? .ask : .info, text: status.text, needsModel: status.needsSetup)
                if spoken, micLive { voice.say(status.text) }
                claim()
                return true
            case .settings, .modelSettings, .help: onGuide(mode); claim(); return true
            case .newTask: reset(); onGuide(mode); return true
            case .mute:
                muteMic()
                notice = Notice(text: L("麦克风已关闭。", "Microphone off."))
                claim()
                return true
            case .hide: clearNumbers(); claim(); return true
            default: break
            }
        }
        let useful = p.commands.allSatisfy {
            switch $0 {
            case .openApp, .click, .point, .pick, .typeText, .scroll, .pressKey, .menu: true
            default: p.commands.count == 1
            }
        }
        let saving = form?.action == .saveDraft
        guard useful || saving else {
            notice = Notice(kind: .ask, text: L("请先说第一步，等我核实后再继续。", "Give the first step on its own so I can check it."))
            claim()
            return true
        }
        let fileOnly = !saving && p.commands.allSatisfy { command in
            switch command {
            case .guide(.blankCells), .mergeSheet: true
            case .fill(let values, let sheet, let tab): interaction == .auto && (sheet || tab != nil || usesSheet(values))
            default: false
            }
        }
        let anchor = fileOnly ? nil : actuator.workingApp.flatMap { Actuator.Window($0) }
        let active = steps.filter { $0.status == .running }.map(\.id)
        phase = .looking
        pilot = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                for id in active { _ = try await self.settled(id) }
                if afterClick { try await Task.sleep(for: .milliseconds(110)) }
                let commands = try self.walkCommands(p.commands, window: anchor, spoken: spoken, clicked: afterClick)
                if saving {
                    guard self.interaction == .auto, !self.textOnly, !reviewDraft,
                          let anchor, self.actuator.workingApp == anchor.app, anchor.current(),
                          !DesktopSession.unavailable, commands == p.commands,
                          case .click = commands.last else { throw AX.Failure.changed }
                    let values: [FieldValue]
                    if commands.count == 1 { values = [] }
                    else if commands.count == 2, case .fill(let fields, false, nil) = commands.first { values = fields }
                    else { throw AX.Failure.refused }
                    self.route = .local
                    try await self.fillForm(values, in: anchor, saving: true)
                } else if reviewDraft {
                    // Never send uncertain speech to the general dispatcher.
                    // Bind the whole draft first, then ask exactly once.
                    guard spoken, self.interaction == .form, commands.count == 1,
                          case .fill(let fields, false, nil) = commands[0],
                          let anchor, self.actuator.workingApp == anchor.app,
                          anchor.current(), !DesktopSession.unavailable,
                          AX.may(anchor.app.bundleIdentifier) else { throw AX.Failure.changed }
                    self.route = .local
                    try await self.fillForm(fields, in: anchor, reviewDraft: true)
                } else {
                    try await self.executeDirect(commands, anchor: anchor)
                }
            } catch is CancellationError {
            } catch {
                // 本机只认一模一样的名字。没找到或者有好几个，交给模型看着界面判断，不让用户去报编号。
                if !Task.isCancelled, form == nil, !reviewDraft, self.handsOver(error), let said = self.turnText {
                    self.clearNumbers()
                    self.steps.removeAll { $0.turn == self.turn && $0.status == .failed }
                    self.ledger.log("handed_to_model")
                    return await self.drive(said, spoken: spoken, allowRecall: false)
                }
                if !Task.isCancelled {
                    if self.walk != nil { self.endWalk() }
                    if saving || form?.action == .fill || reviewDraft { self.goalVerified = false }
                    var message = error.localizedDescription
                    if error is BoundForm.Unsupported {
                        let count = p.commands.reduce(0) { count, command in
                            if case .fill(let fields, _, _) = command { return count + fields.count }
                            return count
                        }
                        if count > 0 {
                            message += saving ? L(" 原计划填写 \(count) 项并保存草稿。", " Plan was to fill \(count) fields and save a draft.")
                                : L(" 原计划填写 \(count) 项。", " Plan was to fill \(count) fields.")
                        }
                    }
                    self.notice = Notice(kind: .attention, text: message)
                }
            }
            guard !Task.isCancelled else { return }
            self.phase = .idle
            self.claim()
            if spoken, self.micLive, !self.speaking {
                if let note = self.notice { self.voice.say(self.guideLine(note.text)) }
                else if let answer = self.answer, Prefs.shared.speaks, let first = Voice.firstSentence(answer.text) {
                    self.voice.say(first, requested: true)
                }
            }
        }
        return true
    }

    private func handsOver(_ error: Error) -> Bool {
        guard interaction == .auto, walk == nil, models.active != nil, !current.contains(where: { [.verified, .review, .running, .waiting].contains($0.status) && $0.verb != "open_app" }) else { return false }
        return switch error {
        case AX.Failure.notFound, AX.Failure.ambiguous, AX.Failure.changed, AX.Failure.unverifiedPoint, AX.Failure.noWindow: true
        default: false
        }
    }

    private func executeDirect(_ commands: [Parsed.Command], anchor: Actuator.Window?) async throws {
        var anchor = anchor
        for action in commands {
            try Task.checkCancellation()
            switch action {
            case .openApp(let id, let name, _):
                let result = try await settled(open(id, name))
                guard result.status == .verified, let app = Actuator.running(id) else { return }
                actuator.workingApp = app
                anchor = Actuator.Window(app)
                continue
            case .guide(.blankCells):
                try await inspectBlanks()
                return
            case .guide(.undoFields):
                try await undoFields()
                return
            case .fill(let fields, let sheet, let worksheet) where interaction == .auto && (sheet || worksheet != nil || usesSheet(fields)):
                try await fillSheet(fields, sheet: worksheet)
                return
            case .mergeSheet(let key, let from, let to, let sheet, let sourceSheet, let verify):
                try await matchSheet(key, from: from, into: to, sheet: sheet, sourceSheet: sourceSheet, verifyTemplate: verify)
                return
            default: break
            }
            guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
            guard let app = actuator.workingApp, !app.isTerminated else { throw AX.Failure.noWindow }
            guard AX.may(app.bundleIdentifier) else { return barred(app, L("这一步", "This step")) }
            guard let window = anchor, window.pid == app.processIdentifier, window.current() else {
                clearNumbers()
                throw AX.Failure.changed
            }
            switch action {
            case .pick(let n): try await choose(n, in: window)
            case .guide(.nextPage), .guide(.previousPage):
                guard var state = guideState, state.window.current() else { throw missingNumbers() }
                state.start = max(0, min((state.items.count - 1) / ControlGuide.pageSize * ControlGuide.pageSize,
                    state.start + (action == .guide(.nextPage) ? 1 : -1) * ControlGuide.pageSize))
                state.readThrough = 0
                present(state)
            case .guide(.readNumbers), .guide(.readMoreNumbers):
                try await readNumbers(in: window, continuing: action == .guide(.readMoreNumbers))
            case .guide(.readSelection):
                guard let f = AX.focused(window.pid), window.contains(f), !AX.protected(f),
                      let text: String = AX.attr(f, kAXSelectedTextAttribute), !text.isEmpty else {
                    throw Brain.Refusal(text: L("请先选中要朗读的文字。", "Select text to read aloud first."))
                }
                answer = Answer(text: String(text.prefix(2400)), outcome: .done)
                voice.say(text, requested: true)
            case .guide(let mode):
                let index = try await self.index(window)
                let fields = index.items.filter(\.editable)
                if mode == .words {
                    let words = try await WindowWords.sight(window, numbered: true).words
                    let list = words.map { ControlGuide.Item(title: $0.text, rect: $0.rect, field: false, element: nil, word: $0) }
                    try showNumbers(list, in: window)
                } else if mode == .nextField || mode == .previousField {
                    guard !fields.isEmpty else { throw AX.Failure.notFound(L("输入框", "text field")) }
                    let next = mode == .nextField
                    let current = fields.firstIndex(where: \.focused) ?? (next ? -1 : 0)
                    let destination = fields[(current + (next ? 1 : -1) + fields.count) % fields.count]
                    try await touch(destination, in: index, window: window)
                } else {
                    let entries = mode == .fields ? fields : index.items.filter(\.actionable)
                    try showNumbers(entries.map { index.guideItem($0) }, in: window)
                }
            case .tableRow(let number, let point):
                guard number > 0 else { throw AX.Failure.changed }
                let index = try await self.index(window)
                let hits = index.items.filter { entry in
                    entry.actionable && entry.role == "AXRow" && index.shot.indexedRows[entry.raw] == number - 1
                }
                let name = L("第\(number)行", "Row \(number)")
                guard let entry = hits.first else {
                    throw Brain.Refusal(text: L("当前看不到第\(number)行。滚动到那一行再试。", "Row \(number) isn’t visible. Scroll to it and try again."))
                }
                if hits.count > 1 || index.shot.partial {
                    try showNumbers(hits.map(index.guideItem), in: window, selection: point ? .point : .activate)
                    notice = Notice(kind: .ask, text: L("请说「\(name)」旁的编号。", "Say the number beside \(name)."))
                    return
                }
                if point { try mark(entry, in: index, window: window, title: name) }
                else { try await touch(entry, in: index, window: window) }
            case .click(let name), .point(let name), .atRow(let name, _, _):
                let index = try await self.index(window)
                let point: Bool
                let hits: [ControlIndex.Entry]
                if case .atRow(_, let within, let hint) = action {
                    point = hint
                    hits = index.matches(name, within: within, point: point)
                    guard !hits.isEmpty else { throw AX.Failure.notFound("\(within) · \(name)") }
                } else {
                    point = action == .point(name)
                    hits = index.matches(name, point: point)
                }
                guard let entry = hits.first else { throw AX.Failure.notFound(name) }
                if !point, interaction == .auto, hits.count > 1, models.active != nil { throw AX.Failure.ambiguous(name, hits.count) }
                if hits.count > 1 || index.shot.partial {
                    try showNumbers(hits.map { index.guideItem($0) }, in: window, selection: point ? .point : .activate)
                    notice = Notice(kind: .ask, text: L("请报出「\(name)」旁的编号。", "Say the number beside “\(name)”."))
                    return
                }
                if point { try mark(entry, in: index, window: window, title: name) }
                else { try await touch(entry, in: index, window: window) }
            case .requestField(let name):
                guard interaction == .form, !textOnly, !AX.sensitiveName(name) else { throw AX.Failure.refused }
                let index = try await self.index(window)
                guard !index.shot.partial else { throw AX.Failure.changed }
                let hits = index.matches(name, fields: true)
                guard let entry = hits.first else { throw AX.Failure.notFound(name) }
                if hits.count > 1 {
                    try showNumbers(hits.map(index.guideItem), in: window, selection: .collectValue)
                    notice = Notice(kind: .ask, text: L("填哪一栏？请说编号。", "Which field? Say its number."))
                    return
                }
                try await requestAndFill(entry.raw, original: index, window: window)
            case .fill(let values, _, _):
                try await fillForm(values, in: window)
            default:
                let first = steps.count
                run(Parsed(commands: [action], unresolved: []))
                guard steps.count > first else { return }
                _ = try await settled(steps[first].id)
            }
            if let last = current.last, last.status != .verified { return }
        }
    }

    func index(_ window: Actuator.Window) async throws -> ControlIndex {
        phase = .looking
        Scan.wake(window.app)
        let shot = try await Scan.ready(window.pid, limit: 3500, budget: 0.65)
        try Task.checkCancellation()
        guard window.matches(shot), window.current() else { throw AX.Failure.changed }
        ledger.log("control_snapshot", ["ms": shot.ms, "elements": shot.elements.count, "partial": shot.partial])
        onScreen = Self.names(in: shot)
        return ControlIndex(shot)
    }

    private func touch(_ entry: ControlIndex.Entry, in index: ControlIndex, window: Actuator.Window) async throws {
        try Task.checkCancellation()
        phase = .working
        let e = index.shot.refs[entry.raw]
        guard window.current(), window.contains(e), !AX.protected(e), AX.frame(e) == entry.rect else { throw AX.Failure.changed }
        let target = Target(kind: "element", ref: "local-\(entry.raw)", label: entry.label,
                            role: entry.role, appId: window.app.bundleIdentifier)
        guard var binding = Actuator.Binding(window.app, target: target, verb: "click", ref: e),
              binding.matches(index.shot, raw: entry.raw, typing: false) else { throw AX.Failure.changed }
        let title = entry.label.isEmpty ? L("所选控件", "selected control") : entry.label
        let id = propose("click", target: target, params: ["origin": "user"],
                         effect: EffectID.equals([("ui:\(window.pid)", "changed")]),
                         title: binding.indexedRow ? L("选中「\(title)」", "Select \(title)") : entry.editable ? L("选择「\(title)」", "Focus \(title)") : L("点击「\(title)」", "Click \(title)"), appId: target.appId, observed: binding)
        let step = try await settled(id)
        if let slip = step.slipped { throw slip == .covered ? AX.Failure.unverifiedPoint : .changed }
    }

    private func mark(_ entry: ControlIndex.Entry, in index: ControlIndex, window: Actuator.Window, title: String) throws {
        if var walk {
            guard interaction == .guide, walk.matches(window) else { throw AX.Failure.changed }
            walk.steps.displayed(UUID())
            self.walk = walk
        }
        guard let target = GuideTarget(window: window, shot: index.shot, raw: entry.raw, note: title, step: guideProgress) else {
            throw AX.Failure.changed
        }
        guard onPoint?(target) == true else {
            if !window.app.isActive, let app = window.app.localizedName {
                throw Brain.Refusal(text: L("请先切回「\(app)」，再说一次。", "Switch back to \(app) and ask again."))
            }
            throw Brain.Refusal(text: L("没法在这里画标记。\(target.directions)", "I couldn’t draw a marker here. \(target.directions)"))
        }
        if let progress = guideProgress {
            walk?.hint = target.directions
            renewWalk()
            notice = Notice(text: progress.prefix + " · " + target.directions)
        } else {
            notice = Notice(text: target.directions)
        }
    }

    func showNumbers(_ items: [ControlGuide.Item], in window: Actuator.Window, selection: ControlGuide.Selection = .activate) throws {
        guard !items.isEmpty else {
            throw Brain.Refusal(text: L("没找到可编号的项目。也可以说“识别窗口文字”。", "No controls to number. Try “number visible text”."))
        }
        guard selection != .collectValue || items.allSatisfy({ $0.field && $0.word == nil }) else { throw AX.Failure.refused }
        let at = UInt64(Ledger.now)
        guard let focus = LiveScene.Focus(AX.app(window.pid)), window.current() else { throw AX.Failure.changed }
        let sample = LiveScene.capture(window.identity, focus: focus, at: at)
        present(ControlGuide(window: window, items: items, sample: sample, selection: selection))
    }

    private func present(_ state: ControlGuide) {
        guideState = state
        numbers = state.page.enumerated().map { i, item in
            ControlMarker(id: i + 1, title: item.title, rect: item.rect, field: item.field, visual: item.word != nil, session: state.identity)
        }
        onNumbers(numbers)
        let more = state.items.count > state.start + numbers.count
        notice = Notice(kind: .ask, text: more
            ? L("说“点三号”或“下一组编号”。", "Say “click three” or “next numbers”.")
            : L("说出编号，或说“隐藏编号”。", "Say a number or “hide numbers”."))
        guideTimeout?.cancel()
        guideTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, !Task.isCancelled else { return }
            self.clearNumbers()
            if self.notice?.kind == .ask { self.notice = nil }
        }
    }

    /// Read a small group without taking over focus. Speaking a number still
    /// goes through the same live element check and action policy as a click.
    private func readNumbers(in window: Actuator.Window, continuing: Bool) async throws {
        guard var state = guideState, state.window.pid == window.pid, state.window.current() else {
            clearNumbers()
            throw missingNumbers()
        }
        let page = state.page
        let first = continuing ? state.readThrough : 0
        guard first < page.count else {
            let message = state.start + page.count < state.items.count
                ? L("这组已读完。说“下一组编号”可以翻页。", "End of this group. Say “next numbers” to change pages.")
                : L("已经读完。说“读出编号”可以再听一次。", "End of the list. Say “read numbers” to repeat.")
            notice = Notice(text: message)
            voice.say(message, requested: true)
            return
        }
        let fresh = try await self.index(window)
        let last = min(first + 5, page.count)
        let group = page[first..<last]
        var words = [WindowWords.Word]()
        if group.contains(where: { $0.word != nil }) {
            words = try await WindowWords.read(window)
        }
        try Task.checkCancellation()
        guard guideState?.identity == state.identity, window.current() else { throw missingNumbers() }
        var lines = [String]()
        for i in first..<last {
            let item = page[i]
            if let word = item.word {
                guard words.contains(where: word.matches) else { clearNumbers(); throw missingNumbers() }
            } else if item.resolve(in: fresh) == nil { clearNumbers(); throw missingNumbers() }
            let name = item.title.isEmpty ? L("未命名", "Unnamed") : String(item.title.prefix(36))
            let spoken = item.context.isEmpty ? name : "\(item.context), \(name)"
            lines.append(L("\(i + 1) 号，\(spoken)。", "\(i + 1), \(spoken)."))
        }
        state.readThrough = last
        present(state)
        let more = last < page.count
        let prompt = more ? L("说“继续读编号”可以接着听。", "Say “read more numbers” to continue.") : ""
        let position = L("编号 \(first + 1) 到 \(last)", "Numbers \(first + 1) to \(last)")
        notice = Notice(kind: .ask, text: more ? position + " · " + prompt : position)
        voice.say((lines + [prompt]).joined(separator: " "), requested: true)
    }

    private func missingNumbers() -> Brain.Refusal {
        Brain.Refusal(text: L("编号已失效。请说“显示编号”再选一次。", "Those numbers expired. Say “show numbers” and choose again."))
    }

    private func choose(_ n: Int, in window: Actuator.Window) async throws {
        guard let state = guideState, state.window.pid == window.pid, state.window.current() else {
            clearNumbers()
            throw missingNumbers()
        }
        let page = state.page
        guard (1...page.count).contains(n) else {
            throw Brain.Refusal(text: L("请从 1 到 \(page.count) 之间选一个编号。", "Choose a number from 1 to \(page.count)."))
        }
        let picked = page[n - 1]
        clearNumbers()
        if let word = picked.word {
            guard let sample = state.sample, word.layout != nil, state.selection == .activate, interaction == .auto,
                  let bounds = AX.frame(window.window),
                  word.present(at: word.center, among: state.items.compactMap(\.word),
                               window: word.id, bounds: bounds, masks: []) else {
                throw Brain.Refusal(text: L("这个编号只能用来定位，请核对后手动操作。", "This number is a visual hint only. Check it and act manually."))
            }
            let target = Target(kind: "point", ref: "word-\(n)", label: word.text, appId: window.app.bundleIdentifier)
            let id = propose("click", target: target, params: ["grounding": "visual", "origin": "user"],
                             effect: EffectID.equals([("ui:\(window.pid)", "changed")]),
                             title: L("点按识别出的「\(word.text)」", "Click detected text “\(word.text)”"), appId: target.appId, source: sample)
            actuator.visual[id] = word
            _ = try await settled(id)
            return
        }
        let fresh = try await self.index(window)
        guard let entry = picked.resolve(in: fresh) else { throw missingNumbers() }
        switch state.selection {
        case .point: try mark(entry, in: fresh, window: window, title: entry.label)
        case .activate: try await touch(entry, in: fresh, window: window)
        case .collectValue:
            guard interaction == .form, entry.editable else { throw AX.Failure.refused }
            try await requestAndFill(entry.raw, original: fresh, window: window)
        }
    }
}

extension ControlGuide.Item {
    @MainActor
    func resolve(in index: ControlIndex) -> ControlIndex.Entry? {
        guard let element, let record else { return nil }
        return index.items.first {
            index.shot.displayFrame($0.raw) == rect && $0.label == title && $0.editable == field && $0.role == role
                && index.shot.refs.indices.contains($0.raw) && CFEqual(index.shot.refs[$0.raw], element)
                && index.shot.guideIdentity($0.raw) == record
        }
    }
}

extension ControlIndex {
    @MainActor
    func guideItem(_ entry: Entry) -> ControlGuide.Item {
        .init(title: entry.label, rect: shot.displayFrame(entry.raw), field: entry.editable, element: shot.refs[entry.raw], word: nil, role: entry.role,
              record: shot.guideIdentity(entry.raw))
    }
}
