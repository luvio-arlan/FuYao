import AppKit

/// 大模型带路的那一段：看屏、问模型、动手、核实、再看。
/// 每一步照样过核心的闸门；说没说完、做没做成，都不由模型说了算。
extension TaskEngine {
    public enum Phase: Sendable, Equatable { case idle, looking, thinking, planning, answering, working, asking }

    /// 这句话由谁来做。
    public enum Route: Sendable, Equatable { case none, local, learned(String), model(String), missing, web(String) }

    public struct Answer: Equatable, Sendable {
        public typealias Outcome = CompletionOutcome
        public var text: String
        public var outcome = Outcome.saying
        /// 模型说完成、但没有核实到的步数。
        public var unverified = 0
        public var model = ""
        public internal(set) var blankCheck: BlankCheck?
        public internal(set) var reportPosition: ReportPosition?
        public internal(set) var reportAnswer = false
        public internal(set) var webSummary: WebSummary?
    }

    public struct Question: Equatable, Sendable {
        public let text: String
        public let options: [String]
        /// A stale button or keystroke cannot answer a newer question.
        public let id = UUID()
        public internal(set) var page = 0
        public internal(set) var pages = 1
        public internal(set) var localValue = false
        /// The entire proposed choice is already spoken in the prompt.
        public internal(set) var localCheck = false
        var requiresReadback = false
    }

    /// 要发给谁、发什么。用户点头之前，一个字节都不会出去。
    public struct Consent: Equatable, Sendable {
        public let model: String, name: String, host: String
        public let screen: Bool, image: Bool, notes: Bool
        public let windows: [String], files: [String]
        public let masked: [String]
        public let canAskWithoutContext: Bool
        /// 前几句说过的话和做过的事。
        public internal(set) var history = false
        public internal(set) var preview: Data? = nil
        public internal(set) var search: SearchDisclosure? = nil
    }

    public enum ConsentAnswer: Sendable { case once, always, wordsOnly, no }

    /// Each conversation owns its form limit. An asynchronous check cannot
    /// inherit a later conversation’s broader mode.
    @MainActor
    private final class ModelFormLimit {
        @TaskLocal static var active: ModelFormLimit?
        var restricted = false
        var binding: CompletionBinding?
    }

    private struct Bound {
        var verb: String
        var target: Target?
        var raw: Int?
        var look: [String: Any]?
        var params: [String: String]
        var title: String
    }

    struct Done: Sendable { var title: String; var ok: Bool; var text: String }

    // MARK: 入口

    func plan(_ text: String) -> Route {
        if let p = models.active { return .model(p.short) }
        return recall(text).map { .learned($0.example) } ?? .missing
    }

    /// 快路没有完全读懂的一句话，到这里来。先想本机学过没有，再请模型。
    func drive(_ text: String, spoken: Bool = false, allowRecall: Bool = true, continuingGoal: Bool = false) async {
        guard !Task.isCancelled else { return }
        if interaction == .web {
            await searchWeb(text, spoken: spoken)
            if !Task.isCancelled { finishRun() }
            return
        }
        nextImage = nil
        defer { if !Task.isCancelled { nextImage = nil } }
        var goal = interaction == .auto ? Skills.completionGoal(text) : CompletionGoal(kind: .answer)
        // A terse revision may omit the original verb. It cannot release the
        // previous task's evidence requirement or inherit its success.
        if continuingGoal || (interaction == .auto && goal.kind == .answer && !underway.isEmpty
            && Skills.completionGoal(underway).kind != .answer) {
            goal = CompletionGoal(kind: .unresolved)
        }
        var record = Record(text: text, first: !talking,
                            scope: CompletionScope(task: taskId, revision: rev, stops: stops),
                            goal: goal, spoken: spoken)
        do {
            for s in current where s.verb == "open_app" {
                let r = try await settled(s.id)
                if r.status == .verified {
                    follow(r.appId)
                    record.moves.append(["verb": "open_app", "params": ["app": apps[r.appId ?? ""]?.name ?? ""]])
                } else { record.clean = false }
            }
            try Task.checkCancellation()
            try requireResolvedEffects()
            // 有模型时，学过的做法只说给它参考，照不照做由它看着眼前的界面定。没有模型才照着做一遍。
            if allowRecall, record.goal.kind == .answer, interaction == .auto, materials.isEmpty, let h = recall(text) {
                if models.active != nil { record.hint = h.outline }
                else if try await replay(h) {
                    try Task.checkCancellation()
                    finishRun()
                    return
                }
            }
            try Task.checkCancellation()
            try requireResolvedEffects()
            guard let p = models.active else {
                notice = Notice(kind: .ask, text: L("这一步需要模型。可以选本机模型，或连接你常用的服务。", "Choose a local model or connect a service to continue."), needsModel: true)
                finishRun()
                return
            }
            let files: AttachmentScope
            if textOnly || interaction == .guide || interaction == .form || (materials.isEmpty && !talking) {
                files = .empty
            } else {
                files = try await AttachmentScope.verified(text, available: materials,
                                                    previous: talking ? conversationFiles : nil, answering: !allowRecall)
            }
            let limit = ModelFormLimit()
            limit.restricted = continuingGoal || (!underway.isEmpty && Skills.completionGoal(underway).kind == .draft)
            try await ModelFormLimit.$active.withValue(limit) {
                try await converse(p, &record, files: files)
            }
        } catch let issue as UnresolvedEffects {
            // A previous action may have taken effect. Do not ask the model
            // for another route or send a post-action screen in this turn.
            if !Task.isCancelled {
                _ = try? brain.call("clear")
                talking = false
                seenShot = nil
                answer = Answer(text: issue.message, outcome: .partial, unverified: issue.count)
                if spoken, micLive { voice.say(issue.message) }
            }
        } catch let refusal as BoundForm.Unsupported {
            if !Task.isCancelled {
                discardModelClaim()
                notice = Notice(kind: .attention, text: refusal.localizedDescription)
                if spoken, micLive { voice.say(refusal.localizedDescription) }
            }
        } catch let issue as AttachmentScope.Issue {
            if !Task.isCancelled {
                conversationFiles = [:]
                _ = try? brain.call("clear")
                talking = false
                seenShot = nil
                answer = nil
                notice = Notice(kind: .attention, text: issue.localizedDescription)
                if spoken, micLive { voice.say(issue.localizedDescription) }
            }
        } catch is CancellationError {
            _ = try? brain.call("abort")
        } catch let issue as ControlClarification {
            await resolveControl(issue, spoken: spoken)
        } catch let error as AX.Failure {
            _ = try? brain.call("clear")
            talking = false
            seenShot = nil
            if !Task.isCancelled {
                answer = nil
                notice = Notice(kind: .attention, text: error.localizedDescription)
                if spoken, micLive { voice.say(error.localizedDescription) }
            }
        } catch let error as PlanLimit {
            _ = try? brain.call("abort")
            if !Task.isCancelled { notice = Notice(kind: .attention, text: error.text, planLimit: true) }
        } catch {
            _ = try? brain.call("abort")
            if !Task.isCancelled {
                if case LocalIssue.weights = error { models.onDevicePack?.invalidFile() }
                notice = Notice(kind: .attention, text: (error as? LocalizedError)?.errorDescription ?? L("未能完成。", "Couldn’t complete this task."), needsModel: true)
            }
        }
        if !Task.isCancelled, record.scope.accepts(task: taskId, revision: rev, stops: stops) { finishRun() }
    }

    private struct PlanLimit: Error { let text: String }

    private struct UnresolvedEffects: Error {
        let message: String
        let count: Int
    }

    /// Check after a completed response and between parallel calls, before another
    /// read, click or network request. A new instruction has a different turn.
    private func requireResolvedEffects(forNewAction: Bool = false) throws {
        try Task.checkCancellation()
        guard deliveryGate.monitor() != nil else { throw CancellationError() }
        // Light navigation can be inspected and reported. An unverified
        // press cannot authorize a second action, even in a new response.
        let pending = current.filter { $0.status == .review && (!$0.light || (forNewAction && $0.verb == "click")) }
        guard let step = pending.first else { return }
        let text = step.note.isEmpty
            ? L("请核对「\(step.title)」的结果。", "Check the result of “\(step.title)”.")
            : L("\(step.title)：\(step.note)", "\(step.title) · \(step.note)")
        throw UnresolvedEffects(message: text, count: pending.count)
    }

    private func finishRun() {
        basis = nil
        if answer?.text.isEmpty == true { answer = nil }
        if answer == nil, question == nil, let sheet = verifiedSheet {
            answer = Answer(text: sheet.summary, outcome: .done)
        }
        phase = .idle
        actuator.gaze.linger()
        claim()
    }

    private struct Record {
        let text: String
        /// 对话里的第一句。接着上文说的话离开上文就没有意义，不学。
        let first: Bool
        let scope: CompletionScope
        var goal: CompletionGoal
        var binding: CompletionBinding?
        var spoken = false
        var moves: [[String: Any]] = []
        /// 用到了离开这次就没有意义的东西（读文件、写文件），或者有一步结果说不清。
        var clean = true
        var failures: [String] = []
        var inspected = Set<String>()
        var lookups = Set<String>()
        var point: String?
        var completed = 0
        var retry: ShortPlan.Issue?
        /// 以前做成过的类似的事。
        var hint = ""
        /// 离开上文也成立：是第一句，或者从打开应用、打开网址重新开始。
        var standsAlone: Bool { first || ["open_app", "launch_url"].contains(moves.first?["verb"] as? String ?? "") }
    }

    // MARK: 与模型往来

    private func converse(_ p: ModelProfile, _ record: inout Record, files: AttachmentScope) async throws {
        try Task.checkCancellation()
        try p.validate()
        let configured = try brain.call("configure", ["profile": p.wire, "trusted": p.trusted, "watches": p.watches == true, "mask": models.mask])
        let digest = files.digest
        if configured["restarted"] as? Bool == true || digest != conversationFiles {
            talking = false
            seenShot = nil
        }
        conversationFiles = digest
        // 能不能看随应用而变：中途打开的那个可能许可了，也可能没有。
        // 交了文件就先不看屏幕，模型明说要看才看；用户说了只发文字，就一直不看。
        var wants = interaction == .guide || interaction == .form || materials.isEmpty, mute = textOnly
        var sees: Bool { interaction != .ask && wants && !mute && actuator.workingApp.map { AX.may($0.bundleIdentifier) } ?? false }
        if sees {
            try await look(settle: false)
            record.binding = CompletionBinding(record.goal, app: actuator.workingApp, shot: seenShot, adapter: actuator.formAdapter)
        }
        if let limit = ModelFormLimit.active {
            if record.goal.kind == .draft || record.goal.kind == .fields ||
                (record.goal.kind == .unresolved && (record.text.contains("草稿") || record.text.lowercased().contains("draft"))) {
                limit.restricted = true
            }
            limit.binding = record.binding
        }
        if interaction == .form, !sees || seenShot?.windowRef == nil { throw AX.Failure.noWindow }
        if interaction == .form {
            guard let app = actuator.workingApp, let window = Actuator.Window(app) else { throw AX.Failure.noWindow }
            _ = try BoundForm(window, actuator.formAdapter)
        }
        let pre = current.filter { $0.status == .verified }.map(\.title)
        // 控件说不清的窗口，把画面一并给会看图的模型。没许可过就先问一次，只问一次。
        func peek() async -> [String] {
            guard sees, p.vision, interaction == .auto, actuator.painted != nil, p.watches == true || p.local || !askedToWatch else { return [] }
            guard let shot = await picture(p) else { return [] }
            askedToWatch = true
            return [shot]
        }
        /// 刚才变了的地方另给一张放大的，小字和小图标才看得清。
        func closeup() async -> [String] {
            let previous = shownFrame
            shownFrame = seenFrame
            guard p.watches == true || p.local, let old = previous, let new = seenFrame,
                  let prior = old.evidence, let now = new.evidence, prior.token != now.token,
                  prior.sameWindow(as: now), let app = actuator.workingApp, let anchor = Actuator.Window(app),
                  let shot = seenShot, new.matches(shot, in: anchor) else { return [] }
            let result = await Task.detached(priority: .userInitiated) { () -> [String] in
                guard let r = Eyes.changed(old.image, new.image, bounds: new.bounds) else { return [] }
                let area = Eyes.area(around: CGPoint(x: r.midX, y: r.midY), share: max(r.width / new.bounds.width, r.height / new.bounds.height, 0.2) + 0.06, in: new.bounds)
                guard let crop = Eyes.cut(new.image, new.bounds, area) else { return [] }
                return Eyes.jpeg(Eyes.scaled(crop, side: 1000), quality: 0.76).map { [$0.base64EncodedString()] } ?? []
            }.value
            guard seenFrame?.evidence?.token == now.token, seenShot?.sample == shot.sample,
                  app == actuator.workingApp, new.matches(shot, in: anchor) else { return [] }
            return result
        }
        let first = await peek()
        shownFrame = first.isEmpty ? nil : seenFrame
        func open(fresh: Bool, screen: Bool) throws {
            try brain.call("begin", self.opening(record.text, mode: interaction, mute: mute, images: screen ? first : [], hint: record.hint,
                                            done: pre, fresh: fresh, screen: screen, spoken: record.spoken, files: files.files,
                                            hands: interaction == .ask && !mute && !onlyAsked && scopeLock == nil && !p.onDevice, during: underway))
        }
        try Task.checkCancellation()
        try open(fresh: !talking, screen: sees)
        let opening = !talking
        talking = true
        underway = ""

        for round in 0..<40 {
            try Task.checkCancellation()
            guard record.scope.accepts(task: taskId, revision: rev, stops: stops) else { throw CancellationError() }
            switch try await permit(p, files: files, canAskWithoutContext: opening && round == 0) {
            case .no: throw CancellationError()
            case .wordsOnly:
                mute = true
                textOnly = true
                conversationFiles = [:]
                interaction = .ask
                seenShot = nil
                try open(fresh: true, screen: false)
                try brain.call("consent", ["granted": true])
            default: break
            }
            if !first.isEmpty || shownFrame != nil { measure(p) }
            let turn = try await ask(p, holdText: record.goal.kind != .answer || !record.failures.isEmpty || record.retry != nil, owner: record.scope)
            try requireResolvedEffects()
            // 问着问着发现该看屏幕或者该动手：换成能操作的那一种，用用户的原话重新来。
            if interaction == .ask, !mute, turn.calls.contains(where: { $0["name"] as? String == "use_mac" }) {
                ledger.log("question_became_task")
                try brain.call("abort")
                answer = nil
                interaction = .auto
                record.goal = Skills.completionGoal(record.text)
                phase = .looking
                try await converse(p, &record, files: files)
                return
            }
            if interaction == .form {
                // No follow-up request, no parallel side effects, no new
                // observation containing the edits. Verify as one group.
                let fields = try proposedFields(turn.calls)
                guard let shot = seenShot else { throw AX.Failure.changed }
                talking = false
                seenShot = nil
                answer = nil
                _ = try? brain.call("clear")
                try await fillObservedFields(fields, shot: shot)
                if record.spoken, micLive, let notice { voice.say(notice.text) }
                return
            }
            if turn.calls.isEmpty {
                try await close(["summary": answer?.text ?? "", "outcome": "done"], p, record)
                return
            }
            phase = .working
            var items: [[String: Any]] = [], images: [String] = []
            var progressed = false, refresh = false, over = false, verifiedBatch = false
            let rejection = interaction == .auto && !mute
                ? ShortPlan.issue(turn.calls,single:record.retry != nil) : nil
            var replan = rejection
            for c in turn.calls {
                try Task.checkCancellation()
                guard record.scope.accepts(task: taskId, revision: rev, stops: stops) else { throw CancellationError() }
                let id = c["id"] as? String ?? "", name = c["name"] as? String ?? ""
                func say(_ text: String, error: Bool = false) { items.append(["id": id, "text": text, "error": error]) }
                if let rejection {
                    say(rejection.request,error:true)
                    refresh = true
                    continue
                }
                if over { say(L("已经结束，忽略这一步。", "The task has ended. This step was ignored."), error: true); continue }
                guard let input = c["input"] as? [String: Any] else {
                    let reason = c["why"] as? String ?? L("参数不对，没有执行", "Invalid parameters. No action taken.")
                    record.failures.append(reason)
                    say(reason, error: true)
                    continue
                }
                #if DEBUG
                inspectModelCall?(name, input)
                #endif
                if !["act","look","ask","finish","read_file"].contains(name) {
                    try requireResolvedEffects(forNewAction:true)
                }
                switch name {
                case _ where (mute && !["ask", "finish"].contains(name))
                    || (interaction == .ask && !["read_file", "ask", "finish"].contains(name))
                    || ((interaction == .guide || ModelFormLimit.active?.restricted == true)
                        && !["act", "look", "ask", "finish"].contains(name)):
                    record.failures.append(L("仅发送文字，未执行操作。", "Text only. No action taken."))
                    say(L("仅回答用户的问题，不能操作窗口或文件。", "Only answer the question. No window or file actions are allowed."), error: true)
                case "act":
                    let entered = steps.count
                    let r = try await act(input["steps"] as? [[String: Any]] ?? [], &record)
                    say(r.text, error: !r.ok)
                    if let reason = r.replan { replan = reason }
                    else if !r.ok { record.failures.append(r.text) }
                    else if r.any, steps.dropFirst(entered).contains(where: { $0.status == .verified && $0.turn == self.turn }) {
                        record.retry = nil
                        verifiedBatch = true
                    }
                    if r.any { record.completed += 1 }
                    if interaction == .guide, r.ok, let hint = record.point {
                        // A pin is the answer. A second pin would compete with
                        // it and might refer to a screen that is about to change.
                        over = true
                        answer = nil
                        if record.spoken, micLive { voice.say(Voice.firstSentence(hint) ?? hint) }
                        notice = Notice(text: hint)
                    }
                    progressed = progressed || r.any
                    refresh = true
                case "look":
                    // 只是多看了一眼，不改变做法，照样可以学。
                    wants = true
                    guard sees else {
                        say(mute ? L("用户这次没有让你看界面。", "Screen access was declined for this request.") : L("看不到界面：没有正在操作的应用，或者系统还没允许扶摇操作它。", "No window is available or access hasn’t been granted."), error: true)
                        continue
                    }
                    try await look(settle: true)
                    if let q = input["find"] as? String, !q.isEmpty {
                        let found = try brain.call("find", ["query": q])["ok"] as? String ?? L("没有找到", "No matches")
                        let novel = record.lookups.insert(found).inserted
                        if novel { say(found) }
                        else { say(L("已经看过相同的结果。请用已显示的控件编号，或说明缺少什么。", "Results are unchanged. Use the visible control IDs or explain what’s missing."), error: true) }
                        progressed = progressed || novel
                    } else if input["image"] as? Bool == true {
                        if images.isEmpty, let shot = await picture(p) { images.append(shot); say(L("画面在下面。", "The window image follows.")) } else { say(L("看不到画面：没有录屏权限，或者这个模型不看图。用文字界面继续。", "No image is available. Continue using the text representation."), error: true) }
                    } else {
                        say(L("现在的界面：", "Current window"))
                        refresh = true
                    }
                case "read_file":
                    record.clean = false
                    if let m = files.file(named: input["name"] as? String), materials.contains(m) {
                        guard record.inspected.insert(m.name).inserted else {
                            say(L("已经读过这份附件。请使用之前看到的内容。", "You have already read this file. Use the previous contents."), error: true)
                            continue
                        }
                        // A long model round may outlive the file the user attached.
                        try await AttachmentScope([m]).verify()
                        guard materials.contains(m) else { throw AttachmentScope.Issue.changed }
                        let body = try JSONSerialization.data(withJSONObject: [
                            "kind": "attachment", "name": m.name, "text": m.modelText, "truncated": m.truncated,
                        ], options: [.withoutEscapingSlashes, .sortedKeys])
                        say(String(decoding: body, as: UTF8.self))
                        progressed = true
                    } else {
                        record.failures.append(L("这次没有授权读取该附件。", "That attachment is outside this request."))
                        say("No attached file by this name is available in this request.", error: true)
                    }
                case "fill_sheet", "fill_cells":
                    record.clean = false
                    let r = try await modelSheet(input, operation: name, inspected: record.inspected, permitted: files, instruction: record.text)
                    say(r.text, error: !r.ok)
                    if r.ok { record.completed += 1 } else { record.failures.append(r.text) }
                    progressed = progressed || r.ok
                    if r.ok, let sheet = verifiedSheet {
                        // The approval covered this exact copy only. End the
                        // turn at the verified receipt, including for parallel
                        // tool calls. Opening it is a separate user action.
                        answer = Answer(text: sheet.summary, outcome: .done)
                        if record.spoken, micLive { voice.say(sheet.summary) }
                        over = true
                    }
                case "write_file":
                    record.clean = false
                    let r = try await write(input["name"] as? String ?? "", input["content"] as? String ?? "", inputs: files)
                    say(r.text, error: !r.ok)
                    if r.ok { record.completed += 1 } else { record.failures.append(r.text) }
                    progressed = progressed || r.ok
                case "ask":
                    if record.spoken { voice.say(input["question"] as? String ?? "") }
                    question = Question(text: input["question"] as? String ?? "", options: (input["options"] as? [String] ?? []).prefix(4).map { $0 })
                    question?.requiresReadback = record.goal.kind != .answer
                    answer = nil
                    say(L("已经问了，等用户回答。", "Question sent. Wait for the user."))
                    over = true
                case "finish":
                    say(L("好。", "OK."))
                    try await close(input, p, record)
                    over = true
                default:
                    record.failures.append(L("不支持这个工具，没有执行。", "Unsupported tool. No action taken."))
                    say(L("没有 \(name) 这个工具", "Unknown tool “\(name)”"), error: true)
                }
                try requireResolvedEffects()
            }
            try Task.checkCancellation()
            if let replan {
                ledger.trace("plan_interrupted", ["reason":replan.rawValue])
                record.clean = false
                if record.retry != nil {
                    // Never turn a second invalid proposal into an open-ended retry loop.
                    try await close([:],p,record)
                    return
                }
                record.retry = replan
            }
            if verifiedBatch, turn.calls.count == 1, !over, sees, files.files.isEmpty,
               try await finishIfVerified(p,record) { return }
            let shows = refresh && sees && !over
            if shows {
                try await look(settle: true)
                if let step = current.last, step.status == .review, step.verb == "click",
                   let basis, let shot = seenShot, !shot.partial, basis.turned(shot,seenWords), !items.isEmpty {
                    let note = L("页面已经换了。没有按旧画面的位置继续操作。", "The page changed. No further action used an old position.")
                    let previous = items.last?["text"] as? String ?? ""
                    items[items.count - 1]["text"] = previous + "\n" + note
                }
                if images.isEmpty { images = await peek() }
                if !images.isEmpty {
                    let close = await closeup()
                    if !close.isEmpty, !items.isEmpty {
                        images += close
                        items[items.count - 1]["text"] = "\(items[items.count - 1]["text"] ?? "")\n" + L("附了两张图：第一张是整个窗口，位置都按它算；第二张只放大了刚才变化的地方，用来看清。", "Two images follow. Use the first, the whole window, for every position. The second only enlarges what just changed.")
                    }
                }
                let flashed = await passing()
                if !flashed.isEmpty, !items.isEmpty {
                    items[items.count - 1]["text"] = "\(items[items.count - 1]["text"] ?? "")\n" + L("刚才一闪而过的字：", "Briefly shown: ") + flashed.joined(separator: L("、", ", "))
                }
            }
            // A local verdict replaces the assistant turn, including its raw
            // tool arguments. Do not append tool results to a cleared session.
            if over, !talking { return }
            let r = try brain.call("results", ["items": items, "images": images, "progressed": progressed, "screen": shows])
            if over { return }
            if r["halt"] as? Bool == true {
                notice = Notice(kind: .attention, text: L("没有找到新的线索。请说出控件名称，或说“显示编号”。", "No new information. Name the control or say “show numbers”."))
                return
            }
        }
        notice = Notice(kind: .attention, text: L("试了很多办法还没做完，我先停在这里。", "Stopped after 40 turns. The task is incomplete."))
    }

    /// 一件事开头要告诉内核的。先起草的那份和真正的这份都从这里来，才可能一字不差。
    func opening(_ text: String, mode: Interaction, mute: Bool = false, images: [String] = [], hint: String, done: [String] = [], fresh: Bool, screen: Bool, spoken: Bool, files: [MaterialFile] = [], hands: Bool = false, during: String = "") -> [String: Any] {
        let now = Date.now.formatted(.dateTime.year().month().day().weekday().hour().minute().locale(Prefs.shared.language.locale))
        return [
            "text": text, "mode": mode.rawValue, "recall": !mute, "images": mute ? [] : images, "hint": mute ? "" : hint, "drawn": mute ? [] : pad.described, "fresh": fresh, "now": now, "done": mute ? [] : done, "screen": screen, "notes": mute ? "" : Prefs.shared.notes, "spoken": spoken, "hands": hands, "during": mute ? "" : during,
            "files": (mute ? [] : files).map { ["name": $0.name, "lines": $0.lineCount, "digest": $0.sha256] as [String: Any] },
        ]
    }

    /// A complete response has been received and the requested edits have
    /// their own receipts. Re-read the original form before deciding whether
    /// to skip both the next model request and the post-edit screen upload.
    private func finishIfVerified(_ p: ModelProfile, _ record: Record) async throws -> Bool {
        let batch = current
        guard interaction == .auto, !textOnly, materials.isEmpty, !acting,
              record.clean, record.failures.isEmpty, record.retry == nil, record.completed > 0,
              ModelFormLimit.active?.restricted == true, let binding = record.binding,
              planFinish.considers(record.goal,actions:batch.map(\.verb)),
              batch.allSatisfy({ $0.status == .verified && $0.verifiedSample != nil }),
              let last = batch.last, let proof = last.verifiedSample else { return false }
        try Task.checkCancellation()
        guard record.scope.accepts(task:taskId,revision:rev,stops:stops),
              let token = deliveryGate.monitor() else { throw CancellationError() }
        let readback = await binding.read(record.goal,after:proof)
        try Task.checkCancellation()
        guard record.scope.accepts(task:taskId,revision:rev,stops:stops),
              deliveryGate.monitor() == token, !acting, current == batch, !textOnly else { throw CancellationError() }
        let verdict = record.goal.assess(readback,loose:0,progressed:true)
        guard verdict.outcome == .done else { return false }
        ledger.log("local_finish", ["evidence":record.goal.kind.rawValue])
        publish(verdict,p,record)
        return true
    }

    private func publish(_ verdict: CompletionGoal.Assessment, _ p: ModelProfile, _ record: Record) {
        goalVerified = verdict.outcome == .done
        ledger.log("goal_checked", ["evidence": record.goal.kind.rawValue, "checked": verdict.check.matched,
                                    "total": verdict.check.matched + verdict.check.missing, "outcome": verdict.outcome.rawValue])
        discardModelClaim()
        answer = Answer(text: verdict.text, outcome: verdict.outcome, unverified: verdict.unverified, model: p.short)
        ledger.trace("answer_ready", ["outcome": verdict.outcome.rawValue])
        if record.spoken, micLive { voice.say(verdict.text) }
    }

    private func close(_ input: [String: Any], _ p: ModelProfile, _ record: Record) async throws {
        try Task.checkCancellation()
        guard record.scope.accepts(task:taskId,revision:rev,stops:stops),
              let token = deliveryGate.monitor() else { throw CancellationError() }
        let said = Answer.Outcome(rawValue: input["outcome"] as? String ?? "") ?? .done
        let blocked = current.filter { [.failed, .review, .stopped, .running, .waiting].contains($0.status) }
        let loose = max(blocked.count, record.failures.count, record.retry == nil ? 0 : 1)
        let some = record.completed > 0 || current.contains { [.verified, .review].contains($0.status) }
        if record.goal.kind != .answer {
            let assessed = current, wasTextOnly = textOnly
            var readback = CompletionGoal.Readback()
            if record.goal.kind == .url, !textOnly {
                let browser = current.last(where: { $0.verb == "launch_url" })?.appId
                    ?? NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap { Bundle(url: $0)?.bundleIdentifier }
                readback.document = Actuator.browserDocument(browser)
            } else if let binding = record.binding, !textOnly {
                readback = await binding.read(record.goal)
            }
            try Task.checkCancellation()
            guard record.scope.accepts(task:taskId,revision:rev,stops:stops),
                  deliveryGate.monitor() == token, current == assessed, !acting,
                  textOnly == wasTextOnly else { throw CancellationError() }
            let verdict = record.goal.assess(readback, loose: loose, progressed: some)
            publish(verdict,p,record)
            return
        }
        var text = input["summary"] as? String ?? ""
        var outcome = said
        // The model's prose cannot turn an unverified tool result into success.
        if loose > 0 {
            discardModelClaim()
            outcome = some ? .partial : .failed
            if let step = blocked.first {
                text = step.note.isEmpty ? L("「\(step.title)」做了，但没看到结果。", "Couldn’t verify “\(step.title)”.") : L("\(step.title)「\(step.note)」", "\(step.title) — \(step.note)")
            } else if record.retry != nil {
                text = L("后续步骤需要重新确认，已停下。", "The remaining steps need another check. I stopped here.")
            } else {
                text = String((record.failures.first ?? L("有一步没有做完。", "Some steps are incomplete.")).prefix(220))
            }
        }
        if text.isEmpty, !turnNotes.isEmpty { text = L("画好了。", "Done.") }
        if text.isEmpty && current.isEmpty { text = L("模型这次没有答上来，再说一次试试。", "The model returned no usable result."); outcome = .failed }
        // A spreadsheet summary comes from the reopened workbook. Do not let
        // a model invent edit counts or imply it changed the original.
        let sheet = verifiedSheet
        if let sheet, outcome == .done, loose == 0 {
            text = sheet.summary
        }
        answer = Answer(text: text, outcome: outcome, unverified: loose, model: p.short)
        if record.spoken, let spoken = Voice.firstSentence(text) {
            voice.say(spoken, replyFrom: outcome == .done && sheet == nil ? p : nil)
        }
        guard outcome == .done, loose == 0, record.clean, record.standsAlone, turn == 1 || !Self.leans(record.text), !record.moves.isEmpty else { return }
        if let r = try? brain.call("learn", ["said": record.text, "moves": record.moves]), r["id"] != nil { saveHabits() }
    }

    /// The decoder stores both natural text and finish(summary). Keep only
    /// the local conclusion via rememberTurn, never the superseded claim.
    private func discardModelClaim() {
        _ = try? brain.call("clear")
        talking = false
        seenShot = nil
    }

    private func permit(_ p: ModelProfile, files: AttachmentScope, canAskWithoutContext: Bool) async throws -> ConsentAnswer {
        try Task.checkCancellation()
        let d = try brain.call("disclose")
        guard d["needed"] as? Bool == true else { return .once }
        let scope = Set(d["scope"] as? [String] ?? [])
        phase = .asking
        consent = Consent(
            model: p.short, name: p.displayName, host: p.host, screen: scope.contains("screen"), image: d["newImage"] as? Bool == true, notes: scope.contains("notes"),
            windows: d["windows"] as? [String] ?? [], files: d["files"] as? [String] ?? [],
            masked: (d["masked"] as? [[String: Any]] ?? []).compactMap { m in
                guard let k = m["kind"] as? String, let n = m["count"] as? Int else { return nil }
                let labels = ["手机号":"phone number", "邮箱":"email", "身份证号":"ID", "银行卡号":"card", "密钥":"key"]
                return L("\(n) 个\(k)", "\(n) × \(labels[k] ?? "sensitive value")")
            },
            canAskWithoutContext: canAskWithoutContext && !scope.isDisjoint(with: ["screen", "files", "notes", "history"]), history: scope.contains("history"), preview: nextImage
        )
        ledger.trace("wait_begin")
        let a = await withCheckedContinuation { consentReply = $0 }
        consent = nil
        nextImage = nil
        try Task.checkCancellation()
        switch a {
        case .always:
            models.trust(p.id, true)
            fallthrough
        case .once:
            // A file can change while the user reads the disclosure.
            try await files.verify()
            try brain.call("consent", ["granted": true])
            ledger.log("egress_allowed", ["always": a == .always])
        case .wordsOnly, .no: break
        }
        return a
    }

    /// 用户对外发许可的回答。
    public func reply(_ a: ConsentAnswer) {
        guard let c = consentReply else { return }
        ledger.trace("wait_end")
        consentReply = nil
        // 附件和搜索每次另说。窗口画面可以一并许可，但要用户在那张卡上亲手选。
        let image = consent?.image == true, onceOnly = consent?.search != nil || consent?.files.isEmpty == false
        if image, !onceOnly, a == .always, let id = models.activeId { models.allowWatching(id, true) }
        consent = nil
        c.resume(returning: onceOnly && a == .always ? .once : a)
        if a == .no {
            talking = false
            _ = try? brain.call("consent", ["granted": false])
            _ = try? brain.call("clear")
        }
    }

    private struct Reply {
        var calls: [[String: Any]] = []
        var webText = ""
    }

    /// 流式步骤只更新进度。协议正常结束并完整解析后，才把调用交给执行者。
    private func ask(_ p: ModelProfile, holdText: Bool = false, owner expected: CompletionScope? = nil) async throws -> Reply {
        // Capture before the first await. Neither transport setup nor a
        // retry may give a stale request ownership of the next revision.
        let owner = expected ?? CompletionScope(task: taskId, revision: rev, stops: stops)
        guard let token = deliveryGate.monitor() else { throw CancellationError() }
        func current() -> Bool {
            !Task.isCancelled && deliveryGate.monitor() == token
                && owner.accepts(task: taskId, revision: rev, stops: stops)
        }
        func checkOwner() throws {
            guard current() else { throw CancellationError() }
        }
        var tries = 0, stale = false
        while true {
            try checkOwner()
            basis = seenShot.map { Basis($0, seenWords, pictured: seenFrame != nil) }
            let r = try brain.call("request")
            guard let body = r["body"] as? String else { throw LocalIssue.invalid }
            let request = ledger.queueRequest()
            var ended = false
            func end(_ status: String) {
                guard !ended else { return }
                ended = true
                ledger.trace("model_end", ["status": status], request: request)
            }
            defer { end(current() ? "error" : "cancelled") }
            let response: LocalRunner.Stream
            if let early = ahead.take(p, body) {
                response = early
                ledger.log("model_ahead_used", request: request)
            } else {
                let transmission = try modelTransmission(p, request: r)
                response = try await models.response(p, request: r, body: Data(body.utf8), refresh: stale) { bytes in
                    guard let transmission else { throw CancellationError() }
                    try transmission.dispatch(self, bytes: bytes)
                }
            }
            try checkOwner()
            phase = .thinking
            let web = interaction == .web
            var pendingSummary = ""
            var tooLong = false
            if !web { answer = holdText ? nil : Answer(text: "", model: p.short) }
            ledger.log("model_request", ["bytes": body.utf8.count, "local": p.local], request: request)

            let requestBegan = Ledger.now
            var received = false
            var status = 200, failure = Data(), sawStep = false, broken: String?, spoke = false
            func on(_ e: [String: Any]) {
                guard current() else { return }
                switch e["type"] as? String {
                case "text":
                    if !spoke { ledger.log("model_first_text", ["latency_ms": Ledger.now - requestBegan], request: request) }
                    spoke = true
                    let fragment = e["text"] as? String ?? ""
                    if web {
                        // A partial stream can contain an unfinished or fabricated
                        // reference. Publish once after the entire reply checks out.
                        guard !tooLong, pendingSummary.utf8.count + fragment.utf8.count <= 16_384 else {
                            tooLong = true
                            return
                        }
                        pendingSummary += fragment
                    } else {
                        if !holdText {
                            phase = .answering
                            if verifiedSheet == nil { answer?.text += fragment }
                        }
                    }
                case "step":
                    if !sawStep {
                        sawStep = true
                        ledger.log("model_first_step", ["latency_ms": Ledger.now - requestBegan], request: request)
                        if interaction == .auto, !textOnly { phase = .planning }
                    }
                case "usage":
                    ledger.log("model_usage", ["input": e["input"] as? UInt64 ?? 0,
                                               "cached": e["cached"] as? UInt64 ?? 0,
                                               "output": e["output"] as? UInt64 ?? 0], request: request)
                case "end":
                    broken = e["stop"] as? String == "broken" ? e["why"] as? String ?? L("回答到一半断了，再说一次试试。", "The reply was interrupted.") : nil
                default: break
                }
            }
            do {
                for try await piece in response {
                    try checkOwner()
                    received = true
                    switch piece {
                    case .status(let c): status = c
                    case .data(let d): if status == 200 { brain.feed(d).forEach(on) } else if failure.count < 20_000 { failure += d.prefix(20_000 - failure.count) }
                    }
                }
            } catch {
                try checkOwner()
                let code = (error as? URLError)?.code.rawValue ?? -1
                ledger.log("model_transport_error", ["code": code, "started": received, "ms": Ledger.now - requestBegan], request: request)
                end("error")
                if p.onDevice { throw error }
                if Link.retryStartup(error, local: p.local, started: received, retries: tries) {
                    tries += 1
                    try brain.call("abort")
                    try await Task.sleep(for: .milliseconds(400))
                    continue
                }
                throw Brain.Refusal(text: Link.say(error, p))
            }
            try checkOwner()
            var out = Reply()
            if status == 200 {
                let f = try brain.call("finish")
                (f["events"] as? [[String: Any]] ?? []).forEach(on)
                out.calls = f["calls"] as? [[String: Any]] ?? []
                if !sawStep, out.calls.contains(where: { call in
                    guard call["name"] as? String == "act", let input = call["input"] as? [String: Any] else { return false }
                    return (input["steps"] as? [[String: Any]])?.isEmpty == false
                }) {
                    ledger.trace("model_first_step", request: request)
                }
                if !out.calls.isEmpty, !sawStep, !spoke {
                    ledger.log("model_first_tool", ["latency_ms": Ledger.now - requestBegan], request: request)
                }
                end(broken == nil ? "ok" : "error")
                try checkOwner()
                if broken == nil {
                    if web && !tooLong { out.webText = pendingSummary }
                    return out
                }
            }
            end("error")
            var why = broken ?? "", again = broken != nil && !spoke
            if status != 200 {
                if p.plan, status == 429, let root = try? JSONSerialization.jsonObject(with: failure) as? [String: Any],
                   let error = root["error"] as? [String: Any], error["code"] as? String == "subscription_sharing_usage_limit_exceeded" {
                    throw PlanLimit(text: L("已达到 ChatGPT 用量限制。请查看订阅或应用的使用上限。", "A ChatGPT usage limit was reached. Check your plan or app limit."))
                }
                let x = try brain.call("explain", ["status": status, "body": String(decoding: failure.prefix(20_000), as: UTF8.self)])
                (why, again) = (x["text"] as? String ?? L("模型这次没有回答，再说一次试试。", "The model didn’t respond."), x["again"] as? Bool ?? false)
            }
            try brain.call("abort")
            tries += 1
            // 令牌提前失效了：换一把新的再试一次。
            if status == 401, p.plan, !stale { stale = true; continue }
            guard again, tries < 3 else { throw Brain.Refusal(text: why) }
            try await Task.sleep(for: .milliseconds(900 * tries))
        }
    }

    // MARK: 看

    /// 保留全窗稳定检查。已核验的目标另可排除连续三帧中无关的计数变化。
    @discardableResult
    func look(settle: Bool, into fork: Brain? = nil) async throws -> [String: Any] {
        let brain = fork ?? self.brain
        var target = fork == nil && settle && !actuator.gaze.watching ? recentTarget : nil
        if fork == nil { recentTarget = nil }
        var reads = [Scan.Shot]()
        guard let app = actuator.workingApp else { return [:] }
        guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
        Scan.wake(app)
        var last: [String: Any] = [:], latest: Scan.Shot?
        if settle, fork == nil { await actuator.gaze.settle() }
        let begun = Ledger.now
        while true {
            try Task.checkCancellation()
            let shot: Scan.Shot
            do { shot = try await Scan.ready(app.processIdentifier) } catch AX.Failure.changed where Ledger.now - begun < 1500 {
                // 正在换页或换窗口，等它停下来。
                target = nil
                reads.removeAll()
                try await Task.sleep(for: .milliseconds(80))
                continue
            }
            let prepared = try await PreparedScene.prepare(shot)
            try Task.checkCancellation()
            guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
            guard app == actuator.workingApp, !app.isTerminated else { throw AX.Failure.changed }
            last = try brain.observe(prepared.frame)
            latest = shot
            if fork == nil {
                seenShot = shot
                (seenWords, seenFrame) = ([], nil)
                onScreen = prepared.names
                actuator.rest = (app.processIdentifier, prepared.baseline)
            }
            if fork == nil { ledger.trace("observation_ready", ["elements": shot.elements.count, "ms": shot.ms]) }
            ledger.log("screen_read", ["elements": shot.elements.count, "ms": shot.ms, "partial": shot.partial])
            let empty = shot.elements.count < 2, waited = Ledger.now - begun
            if waited > (empty ? 1500 : 800) { break }
            if !empty, !settle || last["changed"] as? Bool == false { break }
            if let proof = target {
                if empty || shot.partial || actuator.gaze.watching
                    || !proof.scope.accepts(task:taskId,revision:rev,stops:stops)
                    || steps.last?.id != proof.action || steps.last?.status != .verified || acting {
                    target = nil
                    reads.removeAll()
                } else if reads.count == 2 {
                    let stable = proof.stable(reads[0],reads[1],shot) && deliveryGate.monitor() != nil
                    ledger.trace("target_wait", ["action_id":proof.action,"outcome":stable ? "local" : "whole","ms":Ledger.now-begun])
                    if stable { break }
                    target = nil
                    reads.removeAll()
                } else {
                    reads.append(shot)
                }
            }
            try await Task.sleep(for: .milliseconds(empty ? 60 : 35))
        }
        if fork != nil || interaction == .auto, let shot = latest {
            if menusRead != app.processIdentifier {
                if fork == nil { menusRead = app.processIdentifier }
                let lines = await AX.menus(app.processIdentifier)
                try Task.checkCancellation()
                _ = try? brain.call("menus", ["app": shot.app, "lines": lines])
            }
            if let seen = try await readPicture(shot, app, fork) { last = seen }
        }
        return last
    }

    /// 控件树里几乎没有东西（自绘的播放器、画布、远程桌面），就把画面上的字认出来补进去。在本机识别，不外发图片。
    private func readPicture(_ shot: Scan.Shot, _ app: NSRunningApplication, _ fork: Brain?) async throws -> [String: Any]? {
        if fork == nil { actuator.painted = nil }
        let poor = shot.isPoor || shot.hasGaps
        // 控件看着不少，也可能漏了要紧的。没对过账就拿画面对一次，对上了一阵子内不用再看。
        guard poor || !shot.partial && audits[shot.pid]?.clears(shot) != true,
              WindowCapture.allowed, let window = Actuator.Window(app), window.matches(shot) else { return nil }
        if fork == nil, poor || audits[shot.pid]?.short == true { actuator.gaze.watch(window) }
        let words: [WindowWords.Word], frame: WindowCapture.Frame
        do { (words, frame) = try await WindowWords.sight(window) } catch is CancellationError { throw CancellationError() } catch {
            ledger.log("screen_words_failed", ["why": String(describing: error)])
            return nil
        }
        guard !words.isEmpty, app == actuator.workingApp, window.matches(shot),
              frame.current(in: window) else { return nil }
        // 认出字的地方，再按位置问一次有没有没挂进控件树的输入框和按钮。
        var full = shot
        let left = poor ? words : words.filter { !shot.explains($0) }
        let hits = await Scan.ask(shot.pid, at: left, known: shot.refs)
        try Task.checkCancellation()
        guard app == actuator.workingApp, window.matches(shot), frame.current(in: window) else { return nil }
        let rest = Scan.adopt(hits, into: &full, words: left)
        if !poor {
            let short = full.elements.count > shot.elements.count || rest.count >= max(3, words.count / 8)
            audits[shot.pid] = Audit(shot, short: short)
            ledger.log("screen_audit", ["words": words.count, "left": left.count, "found": full.elements.count - shot.elements.count])
            guard short else { return nil }
            if fork == nil { actuator.gaze.watch(window) }
        }
        guard let original = full.sample, let extended = LiveScene.enrich(original) else { throw AX.Failure.changed }
        full.sample = extended
        let prepared = try await PreparedScene.prepare(full, words: rest)
        try Task.checkCancellation()
        guard app == actuator.workingApp, let linked = frame.attached(to: full, in: window),
              fork != nil || seenShot?.sample == original else { throw AX.Failure.changed }
        let last = try (fork ?? brain).observe(prepared.frame)
        guard fork == nil else { ahead.painted = true; return last }
        actuator.painted = shot.pid
        (seenShot, seenWords, onScreen, seenFrame) = (full, rest, prepared.names, linked)
        ledger.log("screen_words", ["count": rest.count, "controls": full.elements.count - shot.elements.count])
        return last
    }

    /// 窗口的一张图。只在模型明说看不清、用户又给了录屏权限时才拍。
    private func picture(_ p: ModelProfile) async -> String? {
        guard p.vision, WindowCapture.allowed, let app = actuator.workingApp, let anchor = Actuator.Window(app),
              let shot = seenShot, let sample = shot.sample, !shot.partial, anchor.matches(shot) else { return nil }
        // 刚认过字的那张还新鲜就用它，文字里的位置和画面里的位置出自同一帧。
        let frame: WindowCapture.Frame
        if let recent = seenFrame, recent.matches(shot, in: anchor) {
            frame = recent
        } else {
            seenFrame = nil
            guard seenWords.isEmpty, let raw = try? await WindowCapture.read(anchor, maxSide: 2880),
                  let linked = raw.attached(to: shot, in: anchor) else { return nil }
            frame = linked
        }
        let data = await Task.detached(priority: .userInitiated) { Eyes.jpeg(Eyes.scaled(frame.image, side: 1280), quality: 0.76) }.value
        guard app == actuator.workingApp, let current = seenShot, current.sample == sample,
              frame.matches(current, in: anchor), let data else { return nil }
        seenFrame = frame
        if !p.local { nextImage = data }
        return data.base64EncodedString()
    }

    // MARK: 做

    /// Only an observed edit, focus or indexed row selection explains a
    /// transition. Menus, navigation, coordinates and asynchronous effects
    /// must return the new window to the planner instead of guessing.
    private func continuation(_ step: [String: Any], after previous: Bound,
                              scope: CompletionScope) async throws -> (Done, Bound?) {
        try requireResolvedEffects(forNewAction:true)
        guard let proof = current.last, proof.status == .verified, proof.verb == previous.verb,
              let sample = proof.verifiedSample, let source = seenShot,
              let from = previous.raw, source.elements.indices.contains(from),
              ["type","click"].contains(step["do"] as? String), step["target"] is String,
              step["at"] == nil, step["to"] == nil else { throw ShortPlan.Issue.dependency }
        let change: PlanTransition.Change
        switch previous.verb {
        case "type":
            guard let value = actuator.verifiedText(for:proof.id)
                    ?? (previous.params["replace"] == "true" ? previous.params["text"] : nil)
            else { throw ShortPlan.Issue.dependency }
            change = .value(value)
        case "click" where previous.params.isEmpty:
            if source.elements[from].edit { change = .focus }
            else if source.indexedRows[from] != nil { change = .row }
            else { throw ShortPlan.Issue.dependency }
        default: throw ShortPlan.Issue.dependency
        }

        try await look(settle:false)
        try Task.checkCancellation()
        guard scope.accepts(task:taskId,revision:rev,stops:stops),
              current.last?.id == proof.id, current.last?.status == .verified, !acting,
              deliveryGate.monitor() != nil else { throw CancellationError() }
        guard let live = seenShot, let app = actuator.workingApp, let window = Actuator.Window(app),
              window.matches(source), window.matches(live), let liveSample = live.sample, LiveScene.current(liveSample),
              source.refs.count == source.elements.count, source.refs.count == live.refs.count,
              source.fragments == live.fragments, source.indexedRows == live.indexedRows,
              source.captions == live.captions, source.linkedLabels == live.linkedLabels,
              source.refs.indices.allSatisfy({ CFEqual(source.refs[$0],live.refs[$0]) }),
              let bound = try? bind(step), let next = bound.raw, live.refs.indices.contains(next),
              bound.verb == "type" || bound.verb == "click" && bound.params.isEmpty
        else { throw ShortPlan.Issue.changed }
        func reading(_ shot: Scan.Shot, _ index: Int) -> TargetWait.Reading {
            .init(sample:shot.sample,nodes:shot.elements,frames:shot.frames,target:index,partial:shot.partial)
        }
        var passiveIDs = Set<String>()
        if let adapter = actuator.formAdapter, adapter.app == app, let wait = adapter.wait,
           adapter.read(window)?.usable == true { passiveIDs = wait.passiveIDs }
        let transition = PlanTransition(source:reading(source,from),receipt:sample,change:change,passiveIDs:passiveIDs)
        guard transition.accepts(reading(live,next),now:UInt64(Ledger.now)),
              live.displayFrame(from).isUsable, live.displayFrame(next).isUsable,
              !AX.protected(live.refs[from]), !AX.protected(live.refs[next]) else { throw ShortPlan.Issue.changed }
        if case .row = change, AX.attr(live.refs[from],kAXSelectedAttribute) as Bool? != true {
            throw ShortPlan.Issue.changed
        }
        // Never retry this step under a newly refreshed basis. Any drift
        // requires another model response with a new single-step decision.
        do { return (try await run(bound),bound) }
        catch let f as AX.Failure where f.passing { throw ShortPlan.Issue.changed }
    }

    private func act(_ steps: [[String: Any]], _ record: inout Record) async throws -> (text: String, ok: Bool, any: Bool, replan: ShortPlan.Issue?) {
        guard !steps.isEmpty else { return (L("没有给出步骤", "No steps supplied"), false, false, nil) }
        let overlay = steps.allSatisfy { ["draw","erase"].contains($0["do"] as? String) }
        var previous: Bound?
        var lines: [String] = [], ok = true, any = false
        for (i, s) in steps.enumerated() {
            try Task.checkCancellation()
            guard record.scope.accepts(task: taskId, revision: rev, stops: stops) else { throw CancellationError() }
            let r: Done, b: Bound?
            if i > 0 && interaction == .auto && !overlay {
                do {
                    guard let previous else { throw ShortPlan.Issue.dependency }
                    (r,b) = try await continuation(s,after:previous,scope:record.scope)
                } catch let reason as ShortPlan.Issue {
                    lines.append(reason.request)
                    return (lines.joined(separator:"\n"),false,any,reason)
                }
            } else { (r,b) = try await next(s,i) }
            previous = b
            lines.append(L("\(i + 1). \(r.title)：\(r.text)", "\(i + 1). \(r.title) — \(r.text)"))
            if r.ok {
                if b?.verb != "wait" { any = true }
                if let b, b.verb == "point" {
                    if interaction == .guide {
                        record.point = r.text
                        break
                    }
                }
                if let b, ["draw", "erase"].contains(b.verb) || b.target?.role == ObservationFrame.visual { record.clean = false }
                if let b, !["wait", "point", "draw", "erase"].contains(b.verb) { record.moves.append(["verb": b.verb, "params": b.params].merging(b.look.map { ["look": $0] } ?? [:]) { a, _ in a }) }
            } else {
                ok = false
                // 根本没动手的一步，不影响后来做成的那条路；动了却说不清结果的才算。
                if b != nil { record.clean = false }
                if i + 1 < steps.count { lines.append(L("后面 \(steps.count - i - 1) 步没有执行。", "Skipped the remaining steps (\(steps.count - i - 1)).")) }
                break
            }
        }
        return (lines.joined(separator: "\n"), ok, any, nil)
    }

    func proposedFields(_ calls: [[String: Any]]) throws -> [FieldProposal] {
        guard interaction == .form, !textOnly, calls.count == 1, let call = calls.first,
              let input = call["input"] as? [String: Any] else { throw AX.Failure.refused }
        if call["name"] as? String == "ask" {
            throw ControlClarification(["reason":"field", "action":"type"])
        }
        guard call["name"] as? String == "act", let steps = input["steps"] as? [[String: Any]],
              (1...24).contains(steps.count), steps.allSatisfy({ $0["do"] as? String == "type" }) else {
            throw AX.Failure.refused
        }
        var used = Set<Int>()
        return try steps.map { step in
            let proposed: Bound
            do { proposed = try bind(step) }
            catch let issue as ControlClarification { throw issue }
            catch { throw AX.Failure.refused }
            guard proposed.verb == "type", let raw = proposed.raw, used.insert(raw).inserted,
                  let text = proposed.params["text"], !text.isEmpty, proposed.params["replace"] == "true"
            else { throw AX.Failure.refused }
            return FieldProposal(raw: raw, text: text)
        }
    }

    private func bind(_ step: [String: Any]) throws -> Bound {
        let r = try brain.call("bind", ["step": step])
        if r["verb"] as? String == "clarify" { throw ControlClarification(r) }
        let t = r["target"] as? [String: Any]
        let verb = r["verb"] as? String ?? ""
        if Actuator.semanticVerbs.contains(verb) || verb == "point" {
            let agrees = seenShot.map { basis?.matches(r, shot: $0, words: seenWords) == true } ?? false
            ledger.trace("scene_compared", ["outcome": agrees ? "matched" : "mismatch"])
            guard agrees else { throw AX.Failure.changed }
        }
        let params = r["params"] as? [String: String] ?? [:]
        return Bound(
            verb: verb,
            target: t.map { Target(kind: "element", ref: $0["id"] as? String, label: $0["label"] as? String, role: $0["role"] as? String) },
            raw: t?["raw"] as? Int, look: r["look"] as? [String: Any], params: params,
            title: Self.title(verb, params, t?["label"] as? String)
        )
    }

    /// 前一步可能已经改变了界面，先重看一眼再做下一步。
    /// 指着控件编号的，编号跟着控件走；报坐标的，说的是模型当时那张画面，页面换了就作废，不照旧位置点。
    private func next(_ step: [String: Any], _ i: Int) async throws -> (Done, Bound?) {
        try requireResolvedEffects(forNewAction:true)
        let verb = step["do"] as? String ?? "", placed = ["click", "drag"].contains(verb) && (step["at"] ?? step["to"]) != nil
        guard placed || i > 0 && (step["target"] != nil || ["type", "key", "menu", "scroll"].contains(verb)) else { return try await perform(step) }
        try await look(settle: placed && i > 0)
        if placed, let basis, let shot = seenShot, basis.turned(shot, seenWords) {
            ledger.log("plan_outdated", ["step": i])
            return (Done(title: L("这一步", "This step"), ok: false, text: L("页面已经换了，这个位置是照旧画面说的，没有点。按新的界面重新指", "The page has changed since that position was chosen. Nothing was clicked. Point again in the new window.")), nil)
        }
        return try await perform(step)
    }

    /// 放大核对要用眼前的画面，不用上一页的。模型本来就没看过画面的，不另外拍。
    private func freshen(_ window: Actuator.Window, _ f: CGRect, _ shot: Scan.Shot) async throws {
        try Task.checkCancellation()
        guard let sample = shot.sample, seenShot?.sample == sample, window.matches(shot),
              window.app == actuator.workingApp else { throw AX.Failure.changed }
        if let recent = seenFrame, recent.bounds == f, recent.matches(shot, in: window) { return }
        // Retire the old image *before* an await. If OCR was attached, only
        // a new joint scan can replace it. Never mix those words with new pixels.
        seenFrame = nil
        guard seenWords.isEmpty else { throw AX.Failure.changed }
        guard basis?.pictured == true else { return }
        guard WindowCapture.allowed, let raw = try await WindowCapture.read(window, maxSide: 2880),
              seenShot?.sample == sample, window.app == actuator.workingApp, raw.bounds == f,
              let fresh = raw.attached(to: shot, in: window) else { throw AX.Failure.changed }
        seenFrame = fresh
    }

    /// 看完到动手之间，界面常常自己会变：来了条消息，列表刷新了，用户点了别处。
    /// 这一步还没有发生，就重看一眼再来；还不行，把新的界面交给模型决定，不让整件事停在这里。
    private func perform(_ step: [String: Any]) async throws -> (Done, Bound?) {
        var pass = 0
        while true {
            do { return try await attempt(step) } catch let f as AX.Failure where f.passing && interaction == .auto {
                try requireResolvedEffects(forNewAction:true)
                pass += 1
                ledger.log("step_slipped", ["pass": pass, "why": String(describing: f)])
                guard pass < 3 else {
                    let why = if case .unverifiedPoint = f { L("点不到它，可能被别的东西挡住了", "It couldn’t be clicked. Something may be covering it.") }
                        else { L("界面刚变了，这一步没有执行", "The window just changed. No action taken.") }
                    return (Done(title: L("这一步", "This step"), ok: false, text: why + L("。按新的界面重新找目标", " Find the target again in the new window.")), nil)
                }
                try await Task.sleep(for: .milliseconds(120 * pass))
                try await look(settle: true)
            }
        }
    }

    private func attempt(_ step: [String: Any]) async throws -> (Done, Bound?) {
        try Task.checkCancellation()
        let b: Bound
        do { b = try bind(step) }
        catch let issue as ControlClarification {
            if ModelFormLimit.active?.restricted == true {
                return (Done(title: L("草稿", "Draft"), ok: false, text: L("请核对草稿目标，未执行本步。", "Check the draft target. No action taken on this step.")), nil)
            }
            throw issue
        }
        catch let issue as Brain.Refusal where issue.text == "target_outside_request" {
            // Never follow a guessed ID onto a new page, or continue another
            // parallel call after its target changed under this response.
            throw AX.Failure.changed
        }
        catch { return (Done(title: step["do"] as? String ?? L("这一步", "This step"), ok: false, text: error.localizedDescription + L("，没有执行", " No action taken.")), nil) }
        return (try await run(b), b)
    }

    /// 一步：过闸、执行、等核实。返回的话原样告诉模型，没核实就说没核实。
    private func run(_ b: Bound) async throws -> Done {
        try Task.checkCancellation()
        func no(_ why: String) -> Done { Done(title: b.title, ok: false, text: why) }
        guard interaction == .auto || (interaction == .guide && b.verb == "point") else { return no(L("当前仅允许问答或指引。", "Only answers and guidance are allowed.")) }
        if b.verb == "wait" {
            try await Task.sleep(for: .milliseconds(Int(b.params["ms"] ?? "") ?? 500))
            return Done(title: b.title, ok: true, text: L("等过了", "Finished waiting"))
        }
        // 只在屏幕上画个圈，不碰任何应用，所以不过闸门。
        if b.verb == "point" {
            guard let raw = b.raw, let shot = seenShot, let app = actuator.workingApp, let window = Actuator.Window(app),
                  let target = GuideTarget(window: window, shot: shot, raw: raw, note: b.params["note"] ?? "") else { return no(L("它不在看得见的地方，先滚动过去", "The control is offscreen. Scroll to it first.")) }
            guard onPoint?(target) == true else {
                guard window.app.isActive else { return no(L("请先切回原窗口。", "Switch back to the original window.")) }
                return no(L("没法在这里画标记。\(target.directions)", "I couldn’t draw a marker here. \(target.directions)"))
            }
            return Done(title: b.title, ok: true, text: interaction == .guide ? target.directions : L("圈出来了。等用户自己操作，不要替他点", "Highlighted. Wait for the user to act. Do not click it."))
        }
        // 画在扶摇自己的透明层上，不碰任何应用，也不过闸门。
        if b.verb == "draw" {
            var anchor: CGRect?
            if let raw = b.raw {
                guard let r = frame(of: raw) else { return no(L("它不在看得见的地方，先滚动过去", "The control is offscreen. Scroll to it first.")) }
                anchor = sketchFrame().canvas(r)
            }
            guard let s = pad.draw(b.params, around: anchor) else { return no(L("这一笔画不出来，检查参数", "Couldn’t draw this. Check the parameters.")) }
            sketched(L("在屏幕上画了\(s.name)", "Drew \(s.name) on screen"))
            return Done(title: b.title, ok: true, text: L("画好了，名字是「\(s.name)」", "Drawn as “\(s.name)”"))
        }
        if b.verb == "erase" {
            let n = pad.erase(b.params["name"])
            sketched(L("擦掉了屏幕上的画", "Erased the drawing"))
            return n > 0 ? Done(title: b.title, ok: true, text: L("擦掉了 \(n) 样", "Erased \(n)")) : no(L("屏幕上没有这个名字的画", "Nothing by that name is drawn."))
        }
        var formFence: FormFence?
        if let limit = ModelFormLimit.active, limit.restricted {
            guard b.target != nil, let fence = limit.binding?.fence(verb: b.verb, params: b.params, shot: seenShot, raw: b.raw)
            else { return no(L("未执行。草稿只允许指定内容、原表单和一次保存。", "Skipped. Only the requested content, original form and one draft save are allowed.")) }
            formFence = fence
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let id: String
        var opens: String?
        switch b.verb {
        case "open_app":
            guard let a = find(app: b.params["app"] ?? "") else { return no(L("这台电脑上没有叫这个名字的应用", "No app with that name was found.")) }
            opens = a.id
            seenEnvironment()
            id = propose("open_app", target: Target(kind: "app", label: a.name, appId: a.id), params: b.params, effect: EffectID.equals([("app:\(a.id)", "visible")]), title: L("打开\(a.name)", "Open \(a.name)"), appId: a.id, by: "model")
        case "quit_app":
            guard let a = find(app: b.params["app"] ?? "") else { return no(L("这台电脑上没有叫这个名字的应用", "No app with that name was found.")) }
            guard Actuator.running(a.id) != nil else { return Done(title: b.title, ok: true, text: L("本来就没有开着", "Already closed")) }
            guard a.id != Bundle.main.bundleIdentifier, a.id != "com.apple.finder" else { return no(L("这个应用不能由你来退出", "This app can’t be closed by FuYao.")) }
            seenEnvironment()
            id = propose("quit_app", target: Target(kind: "app", label: a.name, appId: a.id), params: b.params, effect: EffectID.equals([("app:\(a.id)", "absent")]), title: L("退出\(a.name)", "Quit \(a.name)"), appId: a.id, by: "model")
        case "arrange_window":
            guard let how = WindowLayout(rawValue: b.params["how"] ?? "") else { return no(L("窗口不能这样调", "That window layout isn’t supported.")) }
            seenEnvironment()
            guard let step = arrange(how, by: "model") else { throw CancellationError() }
            id = step
        case "launch_url":
            let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap { Bundle(url: $0)?.bundleIdentifier }
            opens = browser
            seenEnvironment()
            id = propose("launch_url", target: Target(kind: "url", ref: b.params["url"], appId: browser), params: b.params, effect: EffectID.equals([("document", "matched")]), title: b.title, appId: browser, by: "model")
            confirmItems[id] = [b.params["url"] ?? ""]
        default:
            guard let app = actuator.workingApp, !app.isTerminated else { return no(L("没有正在操作的应用，先打开一个", "Open an app first.")) }
            guard AX.may(app.bundleIdentifier) else {
                barred(app, L("接下来", "The next step"))
                // 没有许可，再问模型也做不成，就停在这里等用户。
                throw CancellationError()
            }
            guard !DesktopSession.unavailable else { throw AX.Failure.interrupted }
            // 松手的地方、要滚的那一块，先落到屏幕上的一点。
            var end: Actuator.End?
            if b.params["onto_name"] != nil || b.params["to_x"] != nil || b.verb == "scroll" && (b.params["x"] ?? b.params["px"]) != nil {
                end = try await landing(b, in: app)
                guard end != nil else {
                    let name = b.params["onto_name"] ?? ""
                    return no(name.isEmpty ? L("说的那个位置不在窗口里", "That place isn’t in the window.") : L("画面里没有找到「\(name)」，没有动手", "“\(name)” isn’t in the window. Nothing was moved."))
                }
            }
            if b.verb == "scroll", let raw = b.raw, let shot = seenShot, raw >= shot.elements.count, let r = frame(of: raw) {
                // 说的是画面上的字，就滚它底下的那一块。
                var spot = b
                (spot.raw, spot.target) = (nil, nil)
                (spot.params["px"], spot.params["py"]) = ("\(r.midX)", "\(r.midY)")
                return try await run(spot)
            }
            if b.verb == "click", b.target == nil { return try await clickSpot(b, end, in: app, no) }
            if let raw = b.raw, let shot = seenShot, raw >= shot.elements.count {
                return try await clickWord(b, raw - shot.elements.count, end, in: app, no)
            }
            var reference: AXUIElement?
            if let t = b.target {
                guard let raw = b.raw, let shot = seenShot, let ref = t.ref, !ref.isEmpty,
                      shot.refs.indices.contains(raw), shot.elements.indices.contains(raw), !shot.elements[raw].secret else {
                    throw AX.Failure.changed
                }
                reference = shot.refs[raw]
            }
            let target = b.target.map { Target(kind: $0.kind, ref: $0.ref, label: $0.label, role: $0.role, appId: app.bundleIdentifier) } ?? Target(kind: "app", appId: app.bundleIdentifier)
            guard var binding = Actuator.Binding(app, target: target, verb: b.verb, ref: reference) else {
                throw AX.Failure.changed
            }
            if let shot = seenShot {
                guard binding.matches(shot, raw: b.raw, typing: b.verb == "type") else { throw AX.Failure.changed }
            } else if b.verb == "type" || b.target != nil {
                throw AX.Failure.changed
            }
            binding.form = formFence
            let goal = b.verb == "type" ? ("text:\(b.target?.ref ?? "focused")", "present") : ("ui:\(app.processIdentifier)", "changed")
            let submits = b.verb == "press_key" && ["return", "enter"].contains(b.params["key"] ?? "")
            id = propose(b.verb, target: target, params: b.params, effect: EffectID.equals([goal]), title: submits ? L("按回车提交", "Submit with Return") : b.title, appId: app.bundleIdentifier, by: "model", observed: binding)
            actuator.ends[id] = end
        }
        if confirmation?.core.actionId == id, let items = confirmItems[id] { show(items, for: id) }
        let s = try await settled(id)
        if let slip = s.slipped {
            // 没有发生过的一步，不留在记录里，免得看着像失败了好几次。
            steps.removeAll { $0.id == id }
            throw slip == .covered ? AX.Failure.unverifiedPoint : .changed
        }
        switch s.status {
        case .verified:
            follow(opens, was: front)
            return Done(title: s.title, ok: true, text: s.note.isEmpty ? L("做到了，已核实", "Verified") : L("做到了，已核实（\(s.note)）", "Verified (\(s.note))"))
        case .review:
            if b.verb == "click" { return no(L("点击已发出，没有核实目标的响应。请核对，不再操作。", "Click sent, but the result is unverified. Check the target. Do not act again.")) }
            return no(s.note.isEmpty ? L("未核实结果，请先检查。", "Check the unverified result first.") : s.note)
        case .stopped: return no(L("用户没有同意，没有执行。不要再试", "User declined. No action taken. Do not retry."))
        default: return no(s.note.isEmpty ? L("没有做成", "Unsuccessful") : s.note)
        }
    }

    /// 点画面上认出来的字。动手前重读一遍画面，字还在原处才点。
    private func clickWord(_ b: Bound, _ index: Int, _ end: Actuator.End?, in app: NSRunningApplication, _ no: (String) -> Done) async throws -> Done {
        guard b.verb == "click" else { return no(L("这只是画面上的字，只能点，不能输入", "This is only text on screen. It can be clicked, not typed into.")) }
        guard seenWords.indices.contains(index), let window = Actuator.Window(app), let shot = seenShot,
              let frame = seenFrame, frame.matches(shot, in: window),
              seenWords[index].id == frame.id else { throw AX.Failure.changed }
        let word = seenWords[index]
        var params = b.params
        params["origin"] = "model"
        return try await tapPicture(b, word.center, word, params, window,
                                    EffectID.equals([("ui:\(window.pid)", "changed")]), end, no)
    }

    /// 说的那个去处现在在屏幕的哪一点。有编号按控件，没编号按画面核对。
    private func landing(_ b: Bound, in app: NSRunningApplication) async throws -> Actuator.End? {
        guard let window = Actuator.Window(app), let shot = seenShot, window.matches(shot), let f = AX.frame(window.window) else { throw AX.Failure.changed }
        if let raw = b.params["onto"].flatMap({ Int($0) }) {
            guard let r = frame(of: raw) else { return nil }
            let e = shot.refs.indices.contains(raw) ? shot.refs[raw] : nil
            return .init(point: CGPoint(x: r.midX, y: r.midY), element: e, frame: e.flatMap(AX.frame))
        }
        if let x = Double(b.params["px"] ?? ""), let y = Double(b.params["py"] ?? "") { return .init(point: CGPoint(x: x, y: y)) }
        let (kx, ky) = b.verb == "scroll" ? ("x", "y") : ("to_x", "to_y")
        guard let x = Double(b.params[kx] ?? ""), let y = Double(b.params[ky] ?? "") else { return nil }
        let name = b.params["onto_name"] ?? ""
        try await freshen(window, f, shot)
        let image = seenFrame
        let p = name.isEmpty ? placed(x, y, in: f) : try await pinpoint(x, y, note: name, in: f, shot, anchor: window)?.point
        try checkVisual(window, f, shot, image)
        guard let p, f.contains(p) else { return nil }
        return .init(point: p)
    }

    /// 点画面上的一处。先按位置问应用那里是什么控件：问得到，就当它是普通控件，名字和风险都按它自己说的算；
    /// 问不到才按画面点，点之前重看一遍，画面没换才动手。
    private func clickSpot(_ b: Bound, _ end: Actuator.End?, in app: NSRunningApplication, _ no: (String) -> Done) async throws -> Done {
        guard let x = Double(b.params["x"] ?? ""), let y = Double(b.params["y"] ?? "") else { return no(L("没有说清楚要点哪里", "The click location is missing.")) }
        guard let window = Actuator.Window(app), var shot = seenShot, window.matches(shot), let f = AX.frame(window.window) else { throw AX.Failure.changed }
        let note = b.params["note"] ?? ""
        try await freshen(window, f, shot)
        let image = seenFrame
        guard let aim = try await pinpoint(x, y, note: note, in: f, shot, anchor: window) else {
            return no(L("画面里没有找到「\(note)」。先看新的画面，确认它在哪里，或者换个办法", "“\(note)” isn’t in the window. Look at the new image first, or try another way."))
        }
        try checkVisual(window, f, shot, image)
        let p = aim.point
        let near = aim.mark.flatMap { m in m.kind == .word ? seenWords.first { $0.rect == m.rect } : nil }
            ?? (aim.mark == nil ? seenWords.filter { $0.rect.insetBy(dx: -6, dy: -6).contains(p) }.min { $0.rect.width < $1.rect.width } : nil)
        guard f.contains(p) else { throw AX.Failure.changed }
        let probe = WindowWords.Word(text: near?.text ?? note, rect: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2), id: near?.id ?? 0)
        let hits = await Scan.ask(shot.pid, at: [probe], known: [])
        try checkVisual(window, f, shot, image)
        var params = b.params
        (params["x"], params["y"]) = (nil, nil)
        params["origin"] = "model"
        let goal = EffectID.equals([("ui:\(window.pid)", "changed")])
        let id: String
        if let h = hits.first, h.frame.width * h.frame.height < f.width * f.height * 0.2, !h.node.secret {
            let previous = shot.refs.firstIndex(where: { CFEqual($0, h.element) })
            let selected = previous.map { i in
                basis?.sawControl(i, in: shot) == true && shot.frames[i] == h.frame
                    && aim.mark?.kind == .control && aim.mark?.rect == shot.displayFrame(i)
            } ?? false
            let recognized = near.map { word in
                aim.mark?.kind == .word && word.center == p && basis?.saw(word, in: shot) == true
                    && VisualWord.identifies(word.text, label: h.node.label)
                    && word.present(at: p, among: seenWords, window: image?.id ?? 0,
                                    bounds: f, masks: image?.exclusions ?? [])
            } ?? false
            let request = note.isEmpty ? near?.text ?? "" : note
            guard h.frame.contains(p), window.contains(h.element), selected || recognized,
                  (selected && request.isEmpty) || VisualWord.identifies(request, label: h.node.label) else {
                return visualDirection(p, f, no)
            }
            let raw: Int
            if let old = previous { raw = old } else {
                raw = shot.elements.count
                _ = Scan.adopt([h], into: &shot, words: near.map { [$0] } ?? [])
                guard shot.elements.count == raw + 1 else { return try await tapPicture(b, p, near, params, window, goal, end, no) }
            }
            let label = shot.elements[raw].label.isEmpty ? near?.text ?? note : shot.elements[raw].label
            let target = Target(kind: "element", ref: "spot-\(raw)", label: label, role: h.node.role, appId: app.bundleIdentifier)
            guard var binding = Actuator.Binding(app, target: target, verb: "click", ref: h.element),
                  binding.matches(shot, raw: raw, typing: false) else { throw AX.Failure.changed }
            id = propose("click", target: target, params: params, effect: goal, title: b.title, appId: target.appId, by: "model", observed: binding)
        } else { return try await tapPicture(b, p, near, params, window, goal, end, no) }
        actuator.ends[id] = end
        return try await finishClick(id, no)
    }

    private func visualDirection(_ p: CGPoint, _ f: CGRect, _ no: (String) -> Done) -> Done {
        let rect = CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)
        let location = GuideLocation(control: rect, window: f)?.describe("") ?? ""
        let text = L("没有点击。只能确定大致位置。", "No click sent. I could only estimate the location. ") + location
        notice = Notice(kind: .ask, text: text)
        return no(text + L("请用户核对，不要改用其他方式点击。", " Ask the user to check. Do not try another click."))
    }

    private func tapPicture(_ b: Bound, _ p: CGPoint, _ near: WindowWords.Word?, _ params: [String: String], _ window: Actuator.Window, _ goal: String, _ end: Actuator.End?, _ no: (String) -> Done) async throws -> Done {
        guard let shot = seenShot, window.matches(shot), let sample = shot.sample,
              let bounds = AX.frame(window.window), bounds.contains(p) else { throw AX.Failure.changed }
        guard let frame = seenFrame, let word = near, p == word.center,
              end == nil, VisualWord.singleTap(params), basis?.saw(word, in: shot) == true,
              word.present(at: p, among: seenWords, window: frame.id, bounds: bounds, masks: frame.exclusions)
        else { return visualDirection(p, bounds, no) }
        if b.target == nil, let note = params["note"], !note.isEmpty {
            guard VisualWord.identifies(note, label: word.text) else { return visualDirection(p, bounds, no) }
        }
        try checkVisual(window, bounds, shot, frame)
        let target = Target(kind: "point", ref: "spot", label: word.text, appId: window.app.bundleIdentifier)
        var params = params
        params["grounding"] = "visual"
        let id = propose("click", target: target, params: params, effect: goal, title: b.title, appId: target.appId, by: "model", source: sample)
        actuator.visual[id] = word
        return try await finishClick(id, no)
    }

    private func finishClick(_ id: String, _ no: (String) -> Done) async throws -> Done {
        let s = try await settled(id)
        if let slip = s.slipped {
            steps.removeAll { $0.id == id }
            throw slip == .covered ? AX.Failure.unverifiedPoint : .changed
        }
        switch s.status {
        case .verified: return Done(title: s.title, ok: true, text: L("做了，画面有变化", "Done, and the window changed"))
        case .review: return no(L("没能核实点击结果。请核对，不再操作。", "Could not verify the click. Check the result. Do not act again."))
        case .stopped: return no(L("用户没有同意，没有执行。不要再试", "User declined. No action taken. Do not retry."))
        default: return no(s.note.isEmpty ? L("没有做成", "Unsuccessful") : s.note)
        }
    }

    private func frame(of raw: Int) -> CGRect? {
        guard let shot = seenShot else { return nil }
        let r = raw < shot.elements.count ? shot.displayFrame(raw) : seenWords.indices.contains(raw - shot.elements.count) ? seenWords[raw - shot.elements.count].rect : .null
        return r.isUsable ? r : nil
    }

    /// 自己打开了别的应用，就跟过去；用户自己切走的，不跟。
    private func follow(_ id: String?, was front: pid_t? = nil) {
        let mine = ProcessInfo.processInfo.processIdentifier
        if let id, let app = Actuator.running(id) { actuator.workingApp = app }
        else if let now = NSWorkspace.shared.frontmostApplication, let front, now.processIdentifier != front, now.processIdentifier != mine, id != nil { actuator.workingApp = now }
        if let a = actuator.workingApp, AX.may(a.bundleIdentifier) { Scan.wake(a) }
    }

    private func find(app name: String) -> InstalledApp? {
        let q = name.lowercased().replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
        guard q.count > 0 else { return nil }
        if let a = apps.values.first(where: { $0.id.lowercased() == q || $0.names.contains { $0.lowercased() == q } }) { return a }
        let near = apps.values.filter { $0.names.contains { $0.lowercased().contains(q) } }
        return near.count == 1 ? near[0] : nil
    }

    private func write(_ name: String, _ content: String, inputs: AttachmentScope) async throws -> Done {
        guard !content.isEmpty else { return Done(title: L("写文件", "Write file"), ok: false, text: L("内容是空的，没有写", "No content to save")) }
        var file = (name as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ":", with: "-")
        if file.isEmpty || file.hasPrefix(".") { file = L("扶摇文稿.md", "FuYao draft.md") }
        if !["md", "txt", "csv"].contains((file as NSString).pathExtension.lowercased()) { file += ".md" }
        let url = destination(file, reuse: false, beside: inputs.files.first?.url, useDefaultAttachment: false)
        let bytes = Data(content.utf8)
        let plan = FileEffects(checking: inputs.files, results: [(url, MaterialFile.hash(bytes))])
        seenEnvironment()
        let id = propose("save", target: Target(kind: "file", ref: url.path, label: url.lastPathComponent),
                         effect: plan.goal, title: L("写入 \(url.lastPathComponent)", "Save \(url.lastPathComponent)"), appId: nil, payload: bytes, files: plan, by: "model")
        if confirmation?.core.actionId == id || steps.last?.status == .running {
            pendingVersions[id] = Version(actionId: id, output: url, hash: plan.expected[0].1)
        }
        let s = try await settled(id)
        guard s.status == .verified else { return Done(title: s.title, ok: false, text: s.note.isEmpty ? L("没有写成", "File not saved") : s.note) }
        return Done(title: s.title, ok: true, text: L("已写入 \(url.lastPathComponent)，内容核对一致", "Saved \(url.lastPathComponent) and verified the contents."))
    }

    // MARK: 学会的做法

    struct Recalled {
        let id: String, example: String, moves: [[String: Any]]
        /// 当时是怎么做的，一行写完，给模型参考。
        @MainActor var outline: String { moves.map { TaskEngine.title($0["verb"] as? String ?? "", $0["params"] as? [String: String] ?? [:], ($0["look"] as? [String: Any])?["label"] as? String) }.joined(separator: " → ") }
    }

    func recall(_ text: String) -> Recalled? {
        guard let r = try? brain.call("recall", ["said": text, "apps": apps.values.flatMap(\.names)]), let id = r["id"] as? String else { return nil }
        // 说到一半时，只照做那些自己从头开始的；依赖眼前界面的，交给记得上文的模型。
        let starts = (r["moves"] as? [[String: Any]])?.first?["verb"] as? String ?? ""
        guard !talking || ["open_app", "launch_url"].contains(starts) else { return nil }
        return Recalled(id: id, example: r["example"] as? String ?? "", moves: r["moves"] as? [[String: Any]] ?? [])
    }

    /// 照学会的做一遍。每一步仍然过闸、仍然核实；哪一步对不上就停，交给模型接着做。
    private func replay(_ h: Recalled) async throws -> Bool {
        phase = .working
        recalled = h.example
        for m in h.moves {
            let verb = m["verb"] as? String ?? "", params = m["params"] as? [String: String] ?? [:]
            // 快路已经打开过的应用，不必再来一次。
            if verb == "open_app", let a = find(app: params["app"] ?? ""), current.contains(where: { $0.appId == a.id && $0.verb == verb && $0.status == .verified }) { continue }
            var b = Bound(verb: verb, target: nil, raw: nil, look: nil, params: params, title: Self.title(verb, params, nil))
            if let look = m["look"] as? [String: Any] {
                guard let t = try await locate(look) else { return miss(h) }
                b.target = Target(kind: "element", ref: t["id"] as? String, label: t["label"] as? String, role: t["role"] as? String)
                b.raw = t["raw"] as? Int
                b.title = Self.title(verb, params, t["label"] as? String)
            } else if verb == "press_key" {
                let f = try await look(settle: true)["focus"] as? [String: Any]
                b.params["into"] = "\(f?["role"] as? String ?? "") \(f?["label"] as? String ?? "")"
            }
            guard try await run(b).ok else { return miss(h) }
        }
        _ = try? brain.call("score", ["id": h.id, "ok": true])
        saveHabits()
        answer = Answer(text: L("照上次学会的做法做完了，没有联网。", "Done using the steps learned last time. No network needed."), outcome: .done)
        return true
    }

    private func miss(_ h: Recalled) -> Bool {
        _ = try? brain.call("score", ["id": h.id, "ok": false])
        saveHabits()
        recalled = nil
        // If the learned route broke after changing something, replaying
        // the entire user request could duplicate an edit or submission.
        if !current.contains(where: { $0.status == .review }),
           current.contains(where: { $0.status == .verified && !["open_app", "read"].contains($0.verb) }) {
            answer = Answer(text: L("做了一部分。下一步要点的东西变了，我先停在这里。", "Partially completed. Stopped when the next target changed."), outcome: .partial)
            return true
        }
        return false
    }

    private func locate(_ look: [String: Any]) async throws -> [String: Any]? {
        let begun = Ledger.now
        repeat {
            try await self.look(settle: false)
            let r = try brain.call("locate", ["look": look])
            if r["id"] != nil { return r }
            try await Task.sleep(for: .milliseconds(60))
        } while Ledger.now - begun < 1500
        return nil
    }

    /// The same labels describe a live command and a replayed shortcut.
    /// Keep dictated text and control names exactly as the user saw them.
    static func title(_ verb: String, _ p: [String: String], _ label: String?) -> String {
        func cut(_ s: String) -> String {
            let preview = String(s.prefix(19)).replacingOccurrences(of: "\n", with: " ")
            return preview.count > 18 ? preview.prefix(18) + "…" : preview
        }
        let hold = p["hold"] != nil
        let target = cut(label.flatMap { $0.isEmpty ? nil : $0 } ?? L("没有名字的控件", "unnamed control"))
        return switch verb {
        case "open_app": L("打开\(p["app"] ?? "")", "Open \(p["app"] ?? "")")
        case "quit_app": L("退出\(p["app"] ?? "")", "Quit \(p["app"] ?? "")")
        case "launch_url": L("打开 \(URL(string: p["url"] ?? "")?.host() ?? "网页")", "Open \(URL(string: p["url"] ?? "")?.host() ?? "page")")
        case "click" where p["onto_name"] != nil || p["to_x"] != nil:
            (p["onto_name"] ?? "").isEmpty ? L("拖动「\(target)」", "Drag “\(target)”") : L("把「\(target)」拖到「\(cut(p["onto_name"] ?? ""))」", "Drag “\(target)” to “\(cut(p["onto_name"] ?? ""))”")
        case "click" where p["button"] == "right": L("右键点「\(target)」", "Right-click “\(target)”")
        case "click" where p["times"] == "2": L("双击「\(target)」", "Double-click “\(target)”")
        case "click": hold ? L("按住「\(target)」", "Press and hold “\(target)”") : L("点击「\(target)」", "Click “\(target)”")
        case "type": L("输入「\(cut(p["text"] ?? ""))」", "Type “\(cut(p["text"] ?? ""))”")
        case "press_key": hold ? L("按住 \(p["key"] ?? "")", "Hold \(p["key"] ?? "")") : L("按下 \(p["key"] ?? "")", "Press \(p["key"] ?? "")")
        case "arrange_window": WindowLayout(rawValue: p["how"] ?? "")?.title ?? L("调整窗口", "Resize the window")
        case "invoke_menu": L("菜单「\(cut(p["path"] ?? ""))」", "Choose “\(cut(p["path"] ?? ""))”")
        case "point": L("指给你看「\(target)」", "Show “\(target)”")
        case "wait": L("等一等", "Wait")
        case "draw": p["shape"] == "text" ? L("写「\(cut(p["text"] ?? ""))」", "Write “\(cut(p["text"] ?? ""))”") : L("画\(p["name"] ?? "一笔")", "Draw \(p["name"] ?? p["shape"] ?? "")")
        case "erase": L("擦掉画", "Erase")
        case "scroll":
            if p["amount"] == "end" {
                p["direction"] == "up" ? L("滚到顶部", "Scroll to top") : L("滚到底部", "Scroll to bottom")
            } else {
                switch p["direction"] {
                case "up": L("向上滚动", "Scroll up")
                case "left": L("向左滚动", "Scroll left")
                case "right": L("向右滚动", "Scroll right")
                default: L("向下滚动", "Scroll down")
                }
            }
        default: verb
        }
    }

    func loadHabits() {
        if let habitFile, let d = try? Data(contentsOf: habitFile), let o = try? JSONSerialization.jsonObject(with: d) { _ = try? brain.call("loadHabits", ["habits": o]) }
        listHabits()
    }

    private func saveHabits() {
        listHabits()
        guard let habitFile, let o = try? brain.call("habits"), let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        try? d.write(to: habitFile, options: .atomic)
    }

    private func listHabits() {
        let list = (try? brain.call("habits"))?["list"] as? [[String: Any]] ?? []
        habits = list.reversed().map { Habit(id: $0["id"] as? String ?? "", example: $0["example"] as? String ?? "", steps: ($0["moves"] as? [Any])?.count ?? 0, wins: $0["wins"] as? Int ?? 0) }
    }

    public func forget(_ id: String) {
        _ = try? brain.call("forget", ["id": id])
        saveHabits()
    }
}

extension TaskEngine {
    /// Web is a single turn. Only this call constructs its request, from the
    /// exact keywords the user reviewed and the public excerpts just fetched.
    private func searchWeb(_ raw: String, spoken: Bool) async {
        do {
            talking = false
            seenShot = nil
            try brain.call("clear")
            guard raw.utf8.count <= 2_048, let query = try brain.call("searchQuery", ["text": raw])["text"] as? String else {
                throw Brain.Refusal(text: L("请缩短查询词。", "Please shorten the query."))
            }
            let settings = webOptions()
            let chinese = transcript.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
            var client = try SearchClient(settings, query: query)
            let host = client.endpoint.host() ?? settings.provider.title
            let model = settings.summarize ? models.active : nil
            let proposal = SearchDisclosure(query: query, host: host, provider: settings.provider,
                summarizer: model.map { $0.onDevice ? $0.short : $0.short + " · " + $0.host }, onDevice: model?.onDevice == true)
            phase = .asking
            consent = Consent(model: "", name: settings.provider.title, host: host, screen: false, image: false,
                notes: false, windows: [], files: [], masked: [], canAskWithoutContext: false, search: proposal)
            if spoken, micLive {
                voice.say(L("将用\(settings.provider.title)搜索。请说确认、仅搜索或取消。",
                            "Search with \(settings.provider.title)? Say confirm, search only, or cancel."))
            }
            ledger.trace("wait_begin")
            let choice = await withCheckedContinuation { consentReply = $0 }
            consent = nil
            try Task.checkCancellation()
            guard choice != .no else { return }
            phase = .looking
            if !ModelProfile.isLocal(host) {
                let permit = Transmission(self, .search, provider: settings.provider.rawValue, policy: .search)
                client.beforeDispatch = { [weak self] bytes in
                    guard let self else { throw CancellationError() }
                    try permit.dispatch(self, bytes: bytes)
                }
            }
            let hits = try await fetchResults(client)
            try Task.checkCancellation()
            guard interaction == .web else { throw CancellationError() }
            webResults = Array(hits.prefix(5))
            searchProvider = settings.provider
            ledger.log("web_results", ["provider": settings.provider.rawValue, "count": webResults.count])
            guard !webResults.isEmpty else {
                notice = Notice(kind: .info, text: L("没有找到合适的来源，请试试更短的关键词。", "No matching sources. Try shorter keywords."))
                if spoken { voice.say(notice?.text ?? "") }
                return
            }
            if let model, choice == .once {
                guard webResults.contains(where: { !$0.excerpt.isEmpty }) else {
                    throw Brain.Refusal(text: L("搜索结果只有标题，可以打开来源查看原文。", "Only titles were returned. Open a source for the full text."))
                }
                try model.validate()
                guard model == models.active else { throw CancellationError() }
                try brain.call("configure", ["profile": model.wire, "trusted": false, "mask": true])
                try brain.call("begin", [
                    "mode": "web", "text": query, "fresh": true, "replyLanguage": chinese ? "zh" : "en",
                    "now": Date.now.formatted(.dateTime.year().month().day().locale(Prefs.shared.language.locale)),
                    "sources": webResults.map(\.prompt),
                ])
                // The one-time disclosure named this exact model, domain and data.
                try brain.call("consent", ["granted": true])
                let result = try await ask(model)
                try Task.checkCancellation()
                guard interaction == .web, models.active == model else { throw CancellationError() }
                guard result.calls.isEmpty, let checked = WebSummary(result.webText, results: webResults) else {
                    throw Brain.Refusal(text: L("没能核对总结里的引用。可以直接查看来源。", "Couldn’t match the references. You can read the sources below."))
                }
                answer = Answer(text: checked.text, outcome: .done, model: model.short, webSummary: checked)
                if spoken, let spoken = Voice.firstSentence(checked.narration) { voice.say(spoken, replyFrom: model) }
                try brain.call("clear")
            } else if spoken {
                voice.say(webResults.prefix(3).map(\.title).joined(separator: L("。", ". ")))
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled {
                if answer?.outcome == .saying { answer = nil }
                notice = Notice(kind: .attention, text: (error as? Brain.Refusal)?.text ??
                    (webResults.isEmpty ? L("无法连接搜索服务，请检查网络和搜索设置。", "Check the network and search settings.")
                    : L("总结不可用，仍可阅读下方的公开来源。", "Summary unavailable. The sources are still available below.")))
                _ = try? brain.call("clear")
            }
        }
    }
}
