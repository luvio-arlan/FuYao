import AppKit
import Observation

/// 任务引擎。语音、文字、界面点击都汇成一句话，从同一个入口进核心。
/// 它负责转述与执行；放行、确认、失效、完成与否一律听核心的。
@MainActor
@Observable
public final class TaskEngine {
    // MARK: 界面可见的状态

    public enum Status: Sendable, Equatable {
        case waiting, running, verified, review, failed, stopped, undone
    }

    public struct Step: Identifiable, Equatable, Sendable {
        public let id: String
        public let turn: Int
        public let verb: String
        public let title: String
        public let appId: String?
        public var status = Status.waiting
        public var note = ""
        public internal(set) var blockedClick = false
        /// 动手前界面变了，这一步没有发生。重看一眼可以再来。
        var slipped: Slip?
        /// Local proof for the very next plan transition. Never published.
        var verifiedSample: SceneSample?
        enum Slip: Error, Sendable { case changed, covered }
        /// 点开、滚动这类做重了也不要紧的动作。没看到变化时可以接着看、接着做。
        var light = false
        /// 从提交到核验通过的毫秒数。
        public var elapsed: Double?
        public var undoable = false
        var began = Ledger.now
    }

    public struct Confirmation: Equatable, Sendable {
        public let title: String
        public let detail: String
        public internal(set) var items: [String]
        public let action: String
        public internal(set) var sheet: SheetReview? = nil
        /// 会删东西，不只是发东西。
        public var destructive = false
        let core: CoreCommand.Confirm
        let asked = Ledger.now
        public static func == (a: Self, b: Self) -> Bool { a.core.actionId == b.core.actionId && a.items == b.items && a.sheet == b.sheet }
    }

    public struct Notice: Equatable, Sendable {
        public enum Kind: Sendable { case info, ask, attention }
        public var kind = Kind.info
        public var text: String
        /// 可直接撤销的那一步。
        public var undo: String?
        /// 要先请系统允许扶摇操作的应用。
        public var access: Access?
        /// 需要先接一个模型，或换一个模型。
        public var needsModel = false
        public var planLimit = false
        public var offersSample: Sample?
    }

    public struct Access: Equatable, Sendable {
        public let id: String?
        public let name: String
        public init(id: String?, name: String) { (self.id, self.name) = (id, name) }
    }

    public enum Sample: String, Sendable { case quotes, todos }

    public enum Result: Equatable, Sendable {
        case none
        case quotes(QuoteTable)
        case todos(TodoList)
    }

    public internal(set) var transcript = ""
    public private(set) var hearing = false
    /// Read-only and lazy. Speech recognition may revise the entire phrase
    /// up to the last syllable. A preview never has authority to act.
    public var preview: Parsed? {
        guard hearing else { return nil }
        return try? Skills.resolve(VoiceInput.command(transcript), context, previous: interaction).parsed
    }
    public internal(set) var materials: [MaterialFile] = [] {
        didSet {
            if materials != oldValue {
                cancelReport()
                clearOfficeView()
                if !conversationFiles.isEmpty, !conversationFiles.allSatisfy({ url, digest in
                    materials.contains { $0.url == url && $0.sha256 == digest }
                }) {
                    // The previous reply or model question could still carry
                    // removed text, even after the UI has lost the file chip.
                    conversationFiles = [:]
                    (talking, question, answer, seenShot, nextImage) = (false, nil, nil, nil, nil)
                    forgetTalk()
                }
            }
            context.hasAttachments = !materials.isEmpty
            context.documents = materials.map(\.name)
            context.tables = materials.compactMap { $0.isWorkbook || $0.isTable ? $0.name : nil }
        }
    }
    var attachmentBatch: AttachmentBatch?
    @ObservationIgnored var selectedFiles: @MainActor () async throws -> [URL] = {
        try await FinderSelection.shared.read()
    }
    public internal(set) var steps: [Step] = []
    public internal(set) var turn = 0
    public internal(set) var result = Result.none
    public internal(set) var output: URL?
    public internal(set) var confirmation: Confirmation? {
        didSet {
            if let confirmation, confirmation != oldValue { dictation.newQuestion() }
        }
    }
    public internal(set) var notice: Notice?
    public internal(set) var micLive = false
    public internal(set) var micStarting = false
    /// 麦克风开着，但只等人叫名字。
    public internal(set) var standby = false { didSet { if standby != oldValue { dictation.doze(standby) } } }
    /// 正在听人说话。待命不算。
    public var micActive: Bool { (micLive || micStarting) && !standby }
    @ObservationIgnored var attention = Attention()
    @ObservationIgnored var micFaults: [Double] = []
    /// 被叫醒了。界面据此露面。
    @ObservationIgnored public var onWake: () -> Void = {}
    @ObservationIgnored public var onRest: () -> Void = {}
    public private(set) var speaking = false
    public private(set) var voiceFallback = false
    public private(set) var level: Float = 0
    public private(set) var report: TaskReport?
    @ObservationIgnored var goalVerified: Bool?
    public private(set) var apps: [String: InstalledApp] = [:]
    /// Submitted application payload bytes, excluding headers, authentication, local endpoints and downloads.
    public internal(set) var egressBytes = 0
    /// 大模型这一轮在做什么。
    public internal(set) var phase = Phase.idle
    public internal(set) var answer: Answer?
    @ObservationIgnored var reading: ReadingCursor?
    @ObservationIgnored var reportReading: ReportReading?
    @ObservationIgnored var spokenReportTurn: Int?
    @ObservationIgnored public var onCopyAnswer: (String) -> Bool = { _ in false }
    public internal(set) var copyAcknowledgement: ContinuousClock.Instant?
    @ObservationIgnored var localReply: LocalReply?
    public internal(set) var question: Question? {
        didSet {
            if let question, question != oldValue { dictation.newQuestion() }
        }
    }
    public internal(set) var consent: Consent? {
        didSet {
            if let consent, consent != oldValue { dictation.newQuestion() }
        }
    }
    public internal(set) var habits: [Habit] = []
    public internal(set) var numbers: [ControlMarker] = []
    @ObservationIgnored public var onNumbers: ([ControlMarker]) -> Void = { _ in }
    @ObservationIgnored public var onGuide: (Guide) -> Void = { _ in }
    @ObservationIgnored var guideState: ControlGuide?
    var lastForm: FormReceipt?
    @ObservationIgnored var guideTimeout: Task<Void, Never>?
    var walk: WindowWalk? { didSet { context.walking = walk != nil } }
    @ObservationIgnored var walkTimeout: Task<Void, Never>?
    /// 照着哪一次学会的做法在做。
    public internal(set) var recalled: String?
    /// 打字时就告诉用户，这句话会由谁来做。
    public internal(set) var route = Route.none
    public internal(set) var interaction = Interaction.auto
    @ObservationIgnored var scopeLock: Interaction?
    public internal(set) var sourceView = SourceView.collapsed
    public internal(set) var webResults: [WebResult] = [] {
        didSet { sourceView = .collapsed }
    }
    public internal(set) var searchProvider: SearchOptions.Provider?
    @ObservationIgnored var webOptions: () -> SearchOptions = { Prefs.shared.search }
    @ObservationIgnored var fetchResults: @Sendable (SearchClient) async throws -> [WebResult] = { try await $0.search() }

    var acting: Bool { steps.contains { $0.status == .running } }
    public var busy: Bool { importing || preparingReport || acting || phase != .idle }
    /// Typing in another app should not interrupt reading an answer or a
    /// background search. Explicit stop and double Escape still work anywhere.
    public var yieldsToInput: Bool {
        !importing && !preparingReport && busy && interaction.canDriveDesktop && !textOnly && confirmation == nil && consent == nil && question == nil && actuator.hasTarget
    }
    public var current: [Step] { steps.filter { $0.turn == turn } }
    public var idle: Bool { !importing && result == .none && webResults.isEmpty && steps.isEmpty && notice == nil && confirmation == nil && materials.isEmpty && answer == nil && phase == .idle && question == nil }

    // MARK: 内部

    var core = RustCore()
    public let actuator = Actuator()
    public let ledger: Ledger
    let dictation = Dictation()
    let voice = Voice()
    /// 在屏幕上圈出一处给用户看。返回画没画上。
    @ObservationIgnored public var onPoint: ((GuideTarget) -> Bool)?
    /// 该把圈都擦掉了。
    @ObservationIgnored public var onClear: () -> Void = {}
    /// 画在屏幕上的东西。叫停和换话题都留着，擦掉或开始新任务才没有。
    public let pad = Sketchpad()
    @ObservationIgnored public var sketchScreen: () -> SketchFrame = { SketchFrame(screen: CGDisplayBounds(CGMainDisplayID())) }
    /// 本轮的原话，还没记进前情。
    @ObservationIgnored var turnText: String?
    /// 本轮不经过应用、但确实做了的事，如在屏幕上画了什么。
    @ObservationIgnored var turnNotes: [String] = []
    /// 屏幕上有没有画，界面据此给出「擦掉」。
    public internal(set) var drawing = false
    let inflight: URL?
    var taskId: String?
    var rev: UInt64 = 0
    var obsSeq = 0
    /// 最近一次推给核心的完整观察。意图只能引用它，不能引用某一步的核验回读。
    var worldSeq = 0
    var nextId = 0
    var dispatches: [String: CoreCommand.Dispatch] = [:]
    var context = ParseContext()
    var officeTask: Task<Void, Never>?
    var preparingOffice: OfficeSource?
    public internal(set) var reportFiles: [MaterialFile] = []
    var savedHash: String?
    /// 最近一次写盘时的口径与文件；撤销一次写入，就连同口径一起回到上一版。
    struct Version {
        let actionId: String
        var output: URL
        var hash: String
        var sheet: SheetReview?
        var office: OfficeSource?
        var report: OfficeView?
        /// Same bytes can be verified again without a new write. Preserve
        /// the original save ID for undo and the read ID for this receipt.
        var verifiedBy: String?
    }

    /// A receipt only becomes visible when the core commits the readback.
    public var sheetReceipt: SheetReview? { version?.sheet }
    @ObservationIgnored var deliveryTask: Task<Void, Never>?
    @ObservationIgnored var presentFile: @MainActor (URL, Bool) -> Bool = { url, reveal in
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return true
        }
        return NSWorkspace.shared.open(url)
    }
    var version: Version?
    var previous: [String: Version] = [:]
    private var trashed: [String: [MaterialFile]] = [:]
    var pendingVersions: [String: Version] = [:]
    @ObservationIgnored private var lastPending = 0
    /// 叫停时已经交给系统、还等着核实的步数。
    private(set) var checkingStop: Interruption?
    /// 每叫停一次加一。派发了但还没动手的动作发现它变了，就不再动手。
    var stops = 0
    var skipped = Set<String>()
    /// 核心的 dispatch 只表示通过了闸门。准备、指针移动、键盘回退仍可能尚未发生。
    @ObservationIgnored let deliveryGate = DeliveryGate()
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var executing: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var deadlines: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var risk: [String: String] = [:]
    @ObservationIgnored private var approvalChecks: [String: Actuator.Approval] = [:]
    @ObservationIgnored var micIdle: Task<Void, Never>?
    @ObservationIgnored private var micStart: Task<Void, Never>?
    @ObservationIgnored private(set) var micEpoch: UInt64 = 0
    /// 别的应用是不是正在外放。测试里换成固定答案。
    @ObservationIgnored var loud: () -> Bool = { Speakers.playing() }
    @ObservationIgnored var startInput: (@MainActor ([String], AppLanguage, Double) async throws -> Void)?

    public let models: ModelStore
    let brain = Brain()
    @ObservationIgnored let ahead = Ahead()
    #if DEBUG
    @ObservationIgnored var inspectModelCall: ((String, [String: Any]) -> Void)?
    #endif
    let habitFile: URL?
    /// 正在跑的那一轮。新的一句话会等旧的收完尾再开始，对话不会交错。
    @ObservationIgnored var pilot: Task<Void, Never>?
    @ObservationIgnored private var waiters: [String: [UUID: CheckedContinuation<Step, Error>]] = [:]
    @ObservationIgnored var conversationFiles: [URL: String] = [:]
    var textOnly = false
    /// 这次运行里已经问过能不能看窗口画面。
    @ObservationIgnored var askedToWatch = false
    var talking = false
    var consentReply: CheckedContinuation<ConsentAnswer, Never>?
    var confirmItems: [String: [String]] = [:]
    var seenShot: Scan.Shot? {
        didSet {
            if seenShot == nil {
                seenWords = []
                seenFrame = nil
                shownFrame = nil
            }
        }
    }
    @ObservationIgnored var recentTarget: VerifiedTarget?
    @ObservationIgnored var planFinish = PlanFinish.configured
    /// 控件读不出来时，从同一个窗口的画面上认出来的字。
    @ObservationIgnored var seenWords: [WindowWords.Word] = []
    /// 每个应用最近一次拿画面和控件树对账的结果。
    @ObservationIgnored var audits: [pid_t: Audit] = [:]
    /// 正在回答的这一轮，模型是照着哪一眼拿的主意。
    @ObservationIgnored var basis: Basis?
    /// 那些字所在的画面，原始清晰度。
    @ObservationIgnored var seenFrame: WindowCapture.Frame? {
        didSet { if seenFrame?.evidence?.token != oldValue?.evidence?.token { seenMarks = nil } }
    }
    /// 在那张画面上找到的候选。
    @ObservationIgnored var seenMarks: (token: UUID, list: [Eyes.Mark])?
    /// 上一次给模型看的画面，用来找出哪里变了。
    @ObservationIgnored var shownFrame: WindowCapture.Frame?
    /// 这一轮里正在量或量过眼力的模型。
    @ObservationIgnored var measuring: UUID?
    @ObservationIgnored var onlyAsked = false
    /// 说话时手上还没做完的事。
    @ObservationIgnored var underway = ""
    /// 菜单这一轮已经读过的应用。
    @ObservationIgnored var menusRead: pid_t?
    @ObservationIgnored var nextImage: Data?
    /// 眼前窗口里看得见的名字，只用来帮听写认字。
    var onScreen: [String] = []

    public init(support: URL?, recordActivity: Bool = false) {
        models = ModelStore(support: support)
        habitFile = support?.appending(path: "habits.json")
        ledger = Ledger(url: support?.appending(path: "activity.jsonl"), recording: recordActivity,
                        legacy: support?.appending(path: "ledger.jsonl"))
        inflight = support?.appending(path: "inflight.json")
        actuator.onPointerWait = { [weak self] id, elapsed in
            self?.ledger.trace("pointer_wait", ["action_id": id, "ms": elapsed])
        }
        dictation.onPartial = { [weak self] in self?.hear($0) }
        dictation.onFinal = { [weak self] in self?.heard($0) }
        dictation.onInterrupt = { [weak self] in
            guard let self, self.micLive else { return }
            self.ledger.log("speech_interrupted")
            self.stop()
        }
        voice.onChange = { [weak self] on in
            self?.dictation.playback(on)
            self?.speaking = on
            self?.keepMic()
        }
        voice.onFallback = { [weak self] fallback in self?.voiceFallback = fallback }
        voice.onShare = { [weak self] count in
            guard let self else { throw CancellationError() }
            let ticket = Transmission(self, .speech, provider: "realtime", policy: .speech)
            try ticket.dispatch(self, bytes: count)
            self.ledger.log("tts_sent", ["bytes": count])
        }
        dictation.onLevel = { [weak self] in self?.level = $0 }
        dictation.onFaint = { [weak self] in
            guard let self, self.micActive, !self.busy, self.notice == nil else { return }
            self.ledger.log("mic_faint")
            self.notice = Notice(text: L("几乎听不到声音。靠近一点说，或在系统设置 › 声音 › 输入里把音量调高。",
                                         "I can barely hear anything. Move closer, or raise the input volume in System Settings › Sound."))
        }
        dictation.onFault = { [weak self] error in
            guard let self else { return }
            self.recoverMic(error)
        }
        models.onChange = { [weak self] in
            self?.models.runner?.reset()
            self?.refreshModel()
        }
        loadHabits()
        recover()
    }

    /// Clear conversational authority when changing scope. Keep a loaded
    /// model warm when moving between a question, a guide and an action.
    public func refreshModel() {
        ahead.drop()
        if busy || confirmation != nil { stop() }
        conversationFiles = [:]
        talking = false
        question = nil
        seenShot = nil
        nextImage = nil
        _ = try? brain.call("clear")
    }

    public func loadApps(_ list: [InstalledApp]) {
        apps = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        actuator.apps = apps
        context.apps = list.map { AppName(id: $0.id, names: $0.names) }
    }

    /// 面板唤起时记住用户正在用的应用，语义操作只针对它。
    public func summoned() {
        ledger.log("panel_visible")
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier, phase == .idle {
            actuator.workingApp = front
            if AX.may(front.bundleIdentifier) { Scan.wake(front) }
        }
    }

    // MARK: 输入

    public func submit(_ text: String, source: String = "keyboard") {
        let submittedAt = Ledger.now
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        cancelDelivery()
        hearing = false
        voice.hush()
        onClear()
        if question?.localValue == true {
            if VoiceInput.interrupt(text) { return stop() }
            return selectLocalItem(text)
        }
        transcript = text
        if importing { return queueForImport(text, source: source) }
        // 正在等一句「可以」：这句话就是回答，不是新任务。
        if settleAsk(text, spoken: source == "voice") { return }
        if let q = question {
            let choice = parseTurn(text)
            if choice.commands == [.stop] { return stop() }
            if localReply != nil { return answerLocalReply(text, parsed: choice, spoken: source == "voice") }
            if choice.unresolved.isEmpty, choice.commands.count == 1,
               case .guide(let action) = choice.commands[0], action.controlsReply {
                notice = Notice(kind: .ask, text: L("请先回答当前问题，或说“停止”。", "Answer the question first, or say “stop”."))
                return
            }
            if choice.commands.count == 1, choice.unresolved.isEmpty,
               case let .pick(n) = choice.commands[0], !q.options.isEmpty { return answerOption(n, source: source) }
            return continueAnswer(text, source: source)
        }
        if answerFromSearch(text, spoken: source == "voice") { return }
        if answerFromReport(text, spoken: source == "voice") { return }
        let preparing = projectedOffice
        var turnContext = context
        if let preparing {
            turnContext.quoteLens = preparing.plan.quote
            turnContext.todoLens = preparing.plan.todo
        }
        let instruction: Skills.Turn
        let suggestion = source == "voice" && materials.isEmpty && scopeLock == nil && !textOnly
            ? Skills.voiceDraft(text) : []
        do {
            if suggestion.isEmpty {
                instruction = try Skills.resolve(text, turnContext, previous: interaction)
            } else {
                let plan = Parsed(commands: [.fill(suggestion, sheet: false, worksheet: nil)], unresolved: [])
                instruction = Skills.Turn(scope: .form, body: text, parsed: plan, answer: nil)
            }
        } catch {
            stop()
            notice = Notice(kind: .attention, text: L("没明白这句话，换个说法试试。", "Couldn’t read this request. Please try again."))
            return
        }
        var parsed = instruction.parsed
        if scopeLock == nil, instruction.scope == .auto, parsed.unresolved.isEmpty,
           parsed.commands.count == 1, case let .guide(action) = parsed.commands[0], action.controlsReply {
            return handleReply(action, spoken: source == "voice")
        }
        webResults = []
        searchProvider = nil
        // A conversational continuation such as “make it shorter” is
        // often not recognized as a grammatical question. Never use that
        // ambiguity to reattach files or the screen after “Question only”.
        let staysPrivate = textOnly && instruction.scope == .auto && parsed.commands.isEmpty
        let requested = scopeLock ?? instruction.scope
        let preview = instruction.form?.action == .preview
        let scope: Interaction = staysPrivate ? .ask : (preview && requested.canDriveDesktop ? .guide : requested)
        if scope == .auto, instruction.scope == .auto, parsed.unresolved.isEmpty, parsed.commands.count == 1,
           case .guide(let action) = parsed.commands[0] {
            if action == .undoFill {
                if lastForm != nil { parsed = Parsed(commands: [.guide(.undoFields)], unresolved: []) }
                else if verifiedSheet != nil { return handleDelivery(.undoCopy, spoken: source == "voice") }
                else {
                    notice = Notice(kind: .attention, text: L("这一步没有可以撤销的填写。", "There’s no fill to undo in this step."))
                    return
                }
            } else if action.isDeliveryAction { return handleDelivery(action, spoken: source == "voice") }
        }
        if !numbers.isEmpty, scope == .auto, let numbered = numberChoice(text) {
            parsed = numbered
        }
        let choice = parsed.commands.count == 1 && parsed.unresolved.isEmpty && parsed.commands.allSatisfy(\.usesGuide)
        let pointChoice = choice && guideState?.selection == .point
        let fieldChoice = choice && guideState?.selection == .collectValue && interaction == .form
        let moving = parsed.unresolved.isEmpty && parsed.commands.count == 1 && parsed.commands[0].walkDirection != nil
        if walk != nil && !moving && !pointChoice { endWalk() }
        enter(pointChoice ? .guide : (fieldChoice ? .form : scope))
        // 用「问」「Ask:」开头，是明说只要回答，不给动手的开关。
        onlyAsked = instruction.body != text
        text = instruction.body
        guard !text.isEmpty else {
            notice = Notice(kind: .ask, text: scope == .web ? L("想查什么？", "What would you like to look up?") : L("想问什么？", "What would you like to ask?"))
            return
        }
        if interaction != .auto {
            let sequence = interaction == .guide && instruction.scope == .guide && GuidedSteps(parsed.commands) != nil
            let free = parsed.unresolved.isEmpty && (sequence || parsed.commands.count == 1) && parsed.commands.allSatisfy { command in
                if command.walkDirection != nil { return interaction == .guide && walk != nil }
                return switch command {
                case .stop, .guide(.newTask), .guide(.mute), .guide(.settings), .guide(.modelSettings), .guide(.modelInfo), .guide(.help), .guide(.hide): true
                case .guide(.blankCells): interaction == .ask && instruction.scope == .ask
                case .point: interaction == .guide
                case .atRow(_,_,let point), .tableRow(_, let point): interaction == .guide && point
                case .requestField: interaction == .form && instruction.scope == .form
                case .fill(_, let sheet, let worksheet):
                    interaction == .form && instruction.scope == .form && !sheet && worksheet == nil
                case .pick, .guide(.previousPage), .guide(.nextPage), .guide(.readNumbers), .guide(.readMoreNumbers): pointChoice || fieldChoice
                default: false
                }
            }
            if !free { parsed = Parsed(commands: [], unresolved: [text]) }
        }
        // 「搜索晴天」是在眼前的应用里搜，还是上网搜，要看用户在做什么。有模型就交给它判断，说明了上网的才直接去。
        if interaction == .auto, models.active != nil, Self.looksUp(parsed), !Self.online(text) { parsed = Parsed(commands: [], unresolved: [text]) }
        if !parsed.commands.contains(where: { $0.usesGuide }) { clearNumbers() }
        if parsed.commands == [.stop] { return stop() }
        if importForReport(parsed, text: text, source: source, inFinder: actuator.workingApp?.bundleIdentifier == "com.apple.finder") { return }
        // 忙着的时候又说了话，把手上这件事一并告诉模型，由它判断是改主意还是补充。
        underway = busy && phase != .idle && interaction == .auto ? turnText ?? "" : ""
        reply(.no)
        let before = pilot
        before?.cancel()
        phase = .idle
        begin(text, source: source, submittedAt: submittedAt)
        (answer, question, recalled, route) = (nil, nil, nil, .none)
        if instruction.form?.action == .saveDraft, interaction != .auto {
            route = .local
            notice = Notice(kind: .ask, text: L("当前模式不允许保存草稿。没有操作窗口。", "This mode cannot save drafts. No action taken."))
            claim()
            return
        }
        if preview && requested.canDriveDesktop {
            route = .local
            notice = Notice(kind: .ask, text: L("没有填写或提交。请分别说出字段和要填写的内容。", "Nothing filled or submitted. Specify each field and the value to enter."))
            claim()
            return
        }
        if interaction == .ask, let value = instruction.answer {
            // A local calculation is a complete, read-only turn. No old
            // model conversation may supply a different numeric result.
            talking = false
            _ = try? brain.call("clear")
            route = .local
            answer = Answer(text: value, outcome: .done)
            ledger.log("local_calculation")
            if source == "voice", micLive, Prefs.shared.speaks { voice.say(value, requested: true) }
            claim()
            return
        }
        if parsed.unresolved.isEmpty {
            if !startDirect(parsed, after: before, spoken: source == "voice", reviewDraft: !suggestion.isEmpty, form: instruction.form) {
                run(parsed, continuing: preparing)
                if !preparingReport { claim() }
                else if source == "voice" { spokenReportTurn = turn }
            }
        } else {
            // Give the planner the complete request. An unresolved suffix
            // can cancel or condition the prefix, even after ASR has settled.
            phase = .looking
            pilot = Task { [weak self] in
                await before?.value
                await self?.drive(text, spoken: source == "voice")
            }
        }
    }

    static func looksUp(_ p: Parsed) -> Bool {
        p.commands.contains { if case .search = $0 { true } else { false } }
    }

    static func online(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["网上", "上网", "网页", "浏览器", "必应", "谷歌", "百度", "bing", "google", "web", "safari", "chrome", "online"].contains { t.contains($0) }
    }

    /// 「以后都允许」说的是往后，不只这一次。
    static func standing(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["以后", "一直", "始终", "总是", "always"].contains { t.contains($0) }
    }

    /// 等用户拿主意的时候，「可以」「不要」就是在回答。别的话照常当成改主意。
    private func settleAsk(_ text: String, spoken: Bool) -> Bool {
        if consent?.search != nil && ["仅搜索", "只搜索", "search only", "sources only"].contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            reply(.wordsOnly)
            return true
        }
        if consent?.canAskWithoutContext == true && ["只发问题", "只发这句话", "question only", "just the question"].contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            reply(.wordsOnly)
            return true
        }
        guard confirmation != nil || consent != nil, let yes = Self.verdict(text, spoken: spoken) else { return false }
        ledger.log("asked_answered", ["yes": yes, "spoken": spoken])
        if confirmation != nil { answer(yes) } else if yes { reply(Self.standing(text) ? .always : .once) } else { stop() }
        return true
    }

    /// 只认整句。听来的「嗯」「好」可能是在和别人说话，不算数；打出来的算。
    static func verdict(_ text: String, spoken: Bool) -> Bool? {
        // Normalize only outer whitespace and sentence endings. Removing
        // letters, particles or internal punctuation can change what was said
        // ("发送了" is a report, "发送" is an instruction).
        var t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, "。！!.".contains(last) { t.removeLast() }
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let yes: Set = ["可以", "确认", "确定", "同意", "允许", "没问题", "执行", "确认执行", "发送", "就这样发", "继续", "ok", "yes", "confirm", "approve", "allow", "allow once", "可以执行", "可以发", "确认发送"]
        let casual: Set = ["好", "行", "嗯", "对", "是", "发", "y", "要"]
        let no: Set = ["不", "不要", "不用", "不行", "别", "别发", "先别", "不发", "不可以", "不同意", "不执行", "先不要", "no", "n", "cancel", "deny", "do not send", "don't send", "don’t send", "不要发", "不要发送", "取消", "拒绝"]
        if yes.contains(t) || (!spoken && casual.contains(t)) { return true }
        return no.contains(t) ? false : nil
    }

    /// Provisional words can dismiss a task, but can never start one.
    /// Do not serialize hundreds of app aliases for every decoder token.
    func hear(_ said: String) {
        guard let partial = heed(said) else { return }
        keepMic()
        voice.hush()
        // 只叫了名字，后面的话还没来。
        guard !partial.isEmpty else { return }
        if question?.localValue == true {
            if VoiceInput.interrupt(partial) { stop() }
            return
        }
        hearing = true
        transcript = partial
        anticipate(partial)
        guard busy || confirmation != nil || consent != nil || speaking else { return }
        if VoiceInput.interrupt(partial)
            || (partial.utf8.count <= 48 && Skills.parse(VoiceInput.command(partial), .init()).commands == [.stop]) {
            if busy || confirmation != nil || consent != nil || speaking { stop() }
        }
    }

    /// 这句话是不是对扶摇说的。待命时听到名字就醒。
    private func heed(_ said: String) -> String? {
        let asked = question != nil || confirmation != nil || consent != nil
        // 正在等一个要原样填进去的值，名字也可能是内容。
        let words = question?.localValue == true && !standby ? said
            : attention.hear(said, standby: standby, asked: asked, busy: busy, now: Ledger.now, loud: loud)
        if words != nil, standby, attention.heeding { wake() }
        return words
    }

    func heard(_ said: String) {
        let words = heed(said)
        attention.finish()
        defer { ahead.turn() }
        guard let text = words else { hearing = false; return }
        keepMic()
        guard !text.isEmpty else { hearing = false; return }
        submit(question?.localValue == true ? text : VoiceInput.command(text), source: "voice")
    }

    #if DEBUG || FUYAO_DEV
    /// Pose the overlay in screenshots without touching the microphone.
    public func poseVoice(_ power: Float?, phrase: String? = nil) {
        micLive = power != nil
        level = power ?? 0
        hearing = phrase != nil
        if let phrase { transcript = phrase }
    }

    public func poseAnswer(_ text: String) async {
        turn += 1
        (interaction, phase) = (.ask, .answering)
        answer = Answer(text: "", model: "示例")
        for c in text {
            answer?.text.append(c)
            try? await Task.sleep(for: .milliseconds(24))
        }
        answer?.outcome = .done
        phase = .idle
    }

    public func poseQuestion(_ text: String, _ options: [String]) {
        turn += 1
        question = Question(text: text, options: options)
    }
    #endif

    public func toggleMic() {
        if micActive { return muteMic(keep: micLive) }
        if standby { return wake() }
        Prefs.shared.voiceUsed = true
        openMic(resting: false)
    }

    func openMic(resting: Bool) {
        micEpoch &+= 1
        let token = micEpoch
        standby = resting
        if !resting { attention.open(loud: loud(), now: Ledger.now) }
        let language = Prefs.shared.spokenLanguage, pause = Prefs.shared.pause.seconds
        voice.hush()
        micStarting = true
        let start = Ledger.now
        micStart = Task { [weak self] in
            guard let self, !Task.isCancelled, self.micEpoch == token else { return }
            defer {
                if self.micEpoch == token {
                    self.micStarting = false
                    self.micStart = nil
                }
            }
            do {
                if let stub = self.startInput {
                    try await stub(self.hints, language, pause)
                } else {
                    try await self.dictation.start(hints: self.hints, language: language, pause: pause)
                }
                guard self.micEpoch == token, !Task.isCancelled else { return }
                self.micLive = true
                self.micStarting = false
                self.ledger.log("mic_on", ["ready_ms": Ledger.now - start])
                self.keepMic()
                // The microphone is ready before any optional AX work starts.
                // A slow or unresponsive app cannot swallow the first syllable.
                if self.startInput == nil, self.interaction.canDriveDesktop {
                    await self.glance()
                    guard self.micEpoch == token, !Task.isCancelled else { return }
                    await self.dictation.updateHints(self.hints)
                }
            } catch {
                guard self.micEpoch == token, !Task.isCancelled else { return }
                let quiet = self.standby
                self.standby = false
                if !quiet { self.notice = Notice(kind: .attention, text: error.localizedDescription) }
            }
        }
    }

    /// 提示音、半句话和音量都收起来，麦克风本身不动。
    func quietDown() {
        voice.hush()
        hearing = false
        level = 0
    }

    public func silence() { voice.hush() }

    public func muteMic(keep: Bool = false) {
        micEpoch &+= 1
        micStart?.cancel()
        micStart = nil
        micStarting = false
        dictation.stop(keep: keep)
        micLive = false
        standby = false
        attention.finish()
        quietDown()
        micIdle?.cancel()
        micIdle = nil
    }

    public func keepMic() {
        micIdle?.cancel()
        let seconds = Prefs.shared.idle.rawValue
        guard micLive, !standby, seconds > 0, !speaking else { return }
        let token = micEpoch
        micIdle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.micEpoch == token, self.micLive else { return }
            // 手上有事，或者正等着回答，就继续听着，随时能打断、能改口。
            if self.busy || self.question != nil || self.confirmation != nil || self.consent != nil { self.keepMic() } else { self.rest() }
        }
    }

    /// A development input recording uses the same recognizer and parser.
    public func speak(from url: URL) async throws {
        muteMic()
        let token = micEpoch
        ledger.log("mic_on")
        micLive = true
        defer { if micEpoch == token { muteMic() } }
        dictation.onPlayed = { [ledger] in ledger.log("speech_end") }
        try await dictation.play(url, hints: hints, language: Prefs.shared.spokenLanguage, pause: Prefs.shared.pause.seconds)
        await dictation.flush()
    }

    /// Visible control labels improve recognition on device.
    func glance() async {
        guard let app = actuator.workingApp, !app.isTerminated, AX.may(app.bundleIdentifier) else { return }
        let shot = await Scan.capture(app.processIdentifier, limit: 1500, budget: 0.25)
        guard !Task.isCancelled, app == actuator.workingApp else { return }
        onScreen = Self.names(in: shot)
    }

    nonisolated static func names(in shot: Scan.Shot) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for e in shot.elements where e.shown && !e.secret {
            let t = (e.label.isEmpty && e.role == "AXStaticText" ? e.value : e.label).trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...24).contains(t.count), t.contains(where: \.isLetter), seen.insert(t).inserted else { continue }
            out.append(t)
            if out.count == 40 { break }
        }
        return out
    }

    /// 帮识别器认准说法和专名，只在本机使用。
    var hints: [String] {
        var hints = question?.options ?? []
        hints += VoiceInput.terms(Prefs.shared.spokenLanguage)
        hints += onScreen
        hints += context.suppliers + context.owners + context.apps.flatMap { $0.names.prefix(1) }
        return hints
    }

    public func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if busy || confirmation != nil { stop() }
        var bad: [String] = []
        for u in urls where !materials.contains(where: { $0.url == u }) {
            do { materials.append(try MaterialFile(url: u)) } catch { bad.append(error.localizedDescription) }
        }
        notice = bad.isEmpty ? nil : Notice(kind: .attention, text: bad.joined(separator: "\n"))
    }

    public func remove(_ m: MaterialFile) {
        if busy || confirmation != nil { stop() }
        materials.removeAll { $0.id == m.id }
        if materials.isEmpty { clearResult() }
    }

    public func reset() {
        deliveryGate.freeze()
        recentTarget = nil
        basis = nil
        endWalk()
        models.runner?.reset()
        reading = nil
        copyAcknowledgement = nil
        cancelDelivery()
        if busy || confirmation != nil { stop() }
        // 换话题不用关麦，正在听就接着听。
        if micLive { dictation.newQuestion(); quietDown() } else { muteMic() }
        onClear()
        clearNumbers()
        lastForm = nil
        clearResult()
        (materials, steps, transcript, notice, report, taskId, turn) = ([], [], "", nil, nil, nil, 0)
        context.chosen = []
        checkingStop = nil
        ledger.endTask()
        dispatches = [:]
        executing.removeAll()
        pendingVersions.removeAll()
        trashed.removeAll()
        core = RustCore()
        persist()
        deadlines.values.forEach { $0.cancel() }
        deadlines.removeAll()
        approvalChecks.removeAll()
        risk.removeAll()
        confirmItems.removeAll()
        skipped.removeAll()
        for group in waiters.values { for c in group.values { c.resume(throwing: CancellationError()) } }
        waiters.removeAll()
        forgetTalk()
        eraseDrawing()
        conversationFiles = [:]
        textOnly = false
        interaction = .auto
        scopeLock = nil
        webResults = []
        searchProvider = nil
        seenShot = nil
        nextImage = nil
        onScreen.removeAll()
        actuator.forget()
        (answer, question, recalled, talking, egressBytes, route) = (nil, nil, nil, false, 0, .none)
    }

    func clearResult() {
        cancelReport()
        clearOfficeView()
        (output, savedHash, version, previous) = (nil, nil, nil, [:])
    }

    // MARK: 叫停、确认、撤销

    private func interruptHands() {
        deliveryGate.freeze()
        recentTarget = nil
        actuator.cancelCue()
        for work in executing.values { work.cancel() }
        approvalChecks.removeAll()
    }

    public func stop() { halt(.stop) }

    private func halt(_ reason: Interruption, input: Double? = nil) {
        let stop = deliveryGate.stop(input:input)
        stops += 1
        let source: [String:any Sendable] = ["source":reason == .takeover ? "takeover" : "stop",
                                            "input_ms":stop.input,"physical":stop.physical]
        ledger.trace("stop_input",source)
        ledger.trace("control_frozen",["frozen_ms":stop.frozen])
        interruptHands()
        ahead.drop()
        basis = nil
        LiveScene.invalidate()
        actuator.gaze.close()
        reportReading = nil
        spokenReportTurn = nil
        cancelReport()
        endWalk()
        if importing { cancelImport(); notice = Notice(text: L("已停止读取。", "Stopped reading files.")) }
        cancelDelivery()
        voice.hush()
        onClear()
        clearNumbers()
        pilot?.cancel()
        cancelLocalReply()
        reply(.no)
        if answer?.outcome == .saying { answer = nil }
        question = nil
        nextImage = nil
        phase = .idle
        guard let taskId else {
            if reason == .takeover { notice = interrupted(reason) }
            return
        }
        ledger.log("cancel_requested")
        confirmation = nil
        send(["type": "cancel", "taskId": taskId, "ts": UInt64(Ledger.now)])
        announceInterruption(reason)
    }

    private func announceInterruption(_ reason: Interruption) {
        checkingStop = acting ? reason : nil
        notice = interrupted(reason)
    }

    public func takeOver(at uptime: TimeInterval? = nil) {
        // Discard any partial spoken before the user took the mouse back.
        halt(.takeover, input:uptime.map { $0 * 1000 })
        if micLive { dictation.newQuestion(); quietDown() }
        ledger.log("user_takeover")
    }

    public func answer(_ approve: Bool) {
        guard let c = confirmation, let taskId else { return }
        confirmation = nil
        ledger.trace("wait_end", ["action_id": c.core.actionId])
        let id = c.core.actionId
        var same = approvalChecks[id]?.matches() ?? true
        var event: [String:Any] = ["type":"confirmReply","taskId":taskId,"actionId":id,"confirmHash":c.core.hash]
        if approve, same, let binding = actuator.bindings[id] {
            if let live = binding.sample() {
                event["type"] = "confirmScene"
                event["live"] = live.json
                event["observation"] = desktopObservation(binding,live,binding.requested)
            } else { same = false }
        }
        if event["live"] == nil { event["approved"] = approve && same }
        event["ts"] = UInt64(Ledger.now)
        if !send(event) { stop(); return }
        if !approve || !same {
            pilot?.cancel()
            phase = .idle
            voice.hush()
            answer = nil
        }
        if approve && !same {
            edit(id) { step in
                step.status = .failed
                step.note = L("界面已变化，确认失效。没有执行。", "The window changed. Approval expired. No action taken.")
            }
            notice = Notice(kind: .attention, text: L("界面变了，刚才的确认不算数了。看一眼，再说一次。", "The window or its contents changed. Check the target and try again."))
            return
        }
        if !approve {
            if steps.first(where: { $0.id == c.core.actionId })?.status == .waiting { edit(c.core.actionId) { $0.status = .stopped; $0.note = L("你没有同意，没有执行", "Declined. No action taken.") } }
            if phase == .idle { announceInterruption(.decline) }
        }
    }

    public func undo(_ id: String? = nil) {
        cancelDelivery()
        if busy || confirmation != nil { stop() }
        let target = if let id { steps.first { $0.id == id } } else { steps.last(where: \.undoable) }
        guard let step = target else {
            notice = Notice(text: L("没有可以撤销的步骤。", "Nothing to undo."))
            return
        }
        guard step.undoable, dispatches[step.id] != nil else { return }
        notice = nil
        if taskId != nil { begin(L("撤销", "Undo"), source: "keyboard", newTurn: false) }
        if enqueueUndo(step) != nil { claim() }
    }

    /// Called inside the current turn for a group. Never fall back to an unrelated edit.
    func enqueueUndo(_ step: Step) -> String? {
        guard step.undoable, let d = dispatches[step.id] else { return nil }
        // 撤销的核验条件由当初的前像给出。
        let effect: String
        var files: FileEffects?
        switch actuator.before[step.id] {
        case .launched(let app): effect = EffectID.equals([("app:\(app)", "absent")])
        case .created(let u):
            let f = FileEffects(results: [(u, "absent")])
            files = f
            effect = f.goal
        case .replaced(let u, let data):
            let f = FileEffects(results: [(u, MaterialFile.hash(data))])
            files = f
            effect = f.goal
        case .trashed:
            guard let originals = trashed[step.id] else { return nil }
            let f = FileEffects(checking: originals)
            files = f
            effect = f.goal
        case .text, .quit, .framed: effect = EffectID.equals([("back:\(step.id)", "yes")])
        case nil: return nil
        }
        var target = d.target
        let bound: Actuator.Binding?
        switch actuator.before[step.id] {
        case .text(let original):
            guard actuator.canRestoreField(step.id) else { return nil }
            bound = original
            if target.kind != "element" {
                target = Target(kind:"element", ref:"undo-" + step.id, role:ControlStamp.role(of:original.identity), appId:original.appKey)
            }
        case .framed(let original, _): bound = original
        default: bound = nil; seenEnvironment()
        }
        return propose("undo", target: target, params: ["actionId": step.id], effect: effect,
                       title: L("撤销「\(step.title)」", "Undo \(step.title)"), appId: step.appId, files: files, observed: bound)
    }

    // MARK: 把读懂的指令变成意图

    func run(_ p: Parsed, continuing: OfficeSource? = nil) {
        var say: Notice?
        let previousSource = continuing ?? activeOffice
        var selection = previousSource?.selection
        var report = previousSource?.plan
        var project = false
        for c in p.commands {
            switch c {
            case .openApp(let id, let name, _):
                open(id, name)
            case .removeApp(let id, let name):
                context.chosen.removeAll { $0 == id }
                let done = steps.last { $0.appId == id && $0.verb == "open_app" }
                if let done, done.status == .verified || done.status == .running {
                    say = Notice(kind: .ask, text: L("\(name)在你改口前已经打开了。", "\(name) opened before your correction."), undo: done.undoable ? done.id : nil)
                }
            case .quitApp(let id, let name):
                if let n = quit(id, name) { say = n }
            case .openUrl(let u):
                launch(u, app: nil, title: L("打开 \(u.replacingOccurrences(of: "https://", with: ""))", "Open \(u.replacingOccurrences(of: "https://", with: ""))"))
            case .search(let q, let app):
                var c = URLComponents(string: "https://www.bing.com/search")!
                c.queryItems = [.init(name: "q", value: q)]
                launch(c.url!.absoluteString, app: app, title: L("搜索「\(q)」", "Search for “\(q)”"))
            case .menu("triple"):
                semantic("press_key", label: nil, params: ["key": "q", "hold": "3000", "gesture": "triple"], title: L("点赞、投币并收藏", "Like, give coins and save")) { Self.onBilibili($0) ? nil : L("先打开一个哔哩哔哩视频，我再替你三连。", "Open a Bilibili video first.") }
            case .menu(let m) where m.hasPrefix("window_"):
                guard let how = WindowLayout(rawValue: String(m.dropFirst(7))) else { break }
                arrange(how)
            case .menu(let m):
                let title = Self.menuTitle(m)
                semantic("invoke_menu", label: title, params: ["command": m], title: title)
            case .scroll(let d, let a):
                let t = a == "end" ? (d == "up" ? L("滚到顶部", "Scroll to top") : L("滚到底部", "Scroll to bottom")) : (d == "up" ? L("向上滚动", "Scroll up") : L("向下滚动", "Scroll down"))
                semantic("scroll", label: nil, params: ["direction": d, "amount": a], title: t)
            case .pressKey(let key):
                semantic("press_key", label: nil, params: ["key": key], title: L("按 \(key)", "Press \(key)"))
            case .guide, .pick, .point, .click, .atRow, .tableRow, .fill, .requestField, .mergeSheet:
                say = Notice(kind: .ask, text: L("请分开说这两步，以便逐项核对。", "Give each step separately so it can be checked."))
            case .typeText(let t):
                semantic("type", label: nil, params: ["text": t], title: L("输入「\(t.prefix(16))\(t.count > 16 ? "…" : "")」", "Type “\(t.prefix(16))\(t.count > 16 ? "…" : "")”"))
            case .reportInputs(let slots):
                route = .local
                guard !slots.isEmpty, slots.allSatisfy(materials.indices.contains), Set(slots).count == slots.count else {
                    let prompt = AttachmentScope.refersToPair(transcript.lowercased())
                        ? AttachmentScope.Issue.pair.localizedDescription
                        : L("请核对附件名称，或说出含扩展名的完整文件名。", "Check the attachments or use the full filenames, including extensions.")
                    notice = Notice(kind: .ask, text: prompt)
                    return
                }
                if slots != selection { report = nil }
                selection = slots
            case .quotes:
                guard gather(.quotes) else { return }
                report = .quotes(QuoteLens(), report?.facts ?? [])
                project = true
            case .todos:
                guard gather(.todos) else { return }
                report = .todos(TodoLens())
                project = true
            case .quoteLens(let l):
                guard let existing = report, existing.quote != nil else { return }
                report = .quotes(l, existing.facts)
                project = true
            case .todoLens(let l):
                guard report?.todo != nil else { return }
                report = .todos(l)
                project = true
            case .fact(let f):
                guard let existing = report, let lens = existing.quote else { return }
                report = .quotes(lens, existing.facts.filter { $0.subject != f.subject } + [f])
                project = true
            case .trash(let count):
                trash(count: count)
            case .sketch(let shape, let color, let text, let size):
                guard let kind = Sketch.Shape(rawValue: shape), let s = pad.quick(kind, color: color, text: text, percent: size) else {
                    say = Notice(kind: .attention, text: L("没能画到屏幕上，请再试一次。", "Couldn’t draw on the screen. Try again."))
                    break
                }
                sketched(L("在屏幕上画了\(s.name)", "Drew \(s.name) on screen"))
                say = Notice(text: L("画好了", "Here it is"))
            case .restyle(let color, let scale, let dx, let dy):
                guard let s = pad.restyle(color: color, percent: scale, dx: dx, dy: dy) else { break }
                sketched(L("改了屏幕上的\(s.name)", "Changed \(s.name) on screen"))
                say = Notice(text: L("改好了", "Updated"))
            case .eraseSketch(let all):
                let n = all ? pad.erase() : pad.erase(last: true)
                sketched(L("擦掉了屏幕上的画", "Erased the drawing"))
                say = Notice(text: n > 0 ? L("擦掉了", "Erased") : L("屏幕上没有画。", "Nothing is drawn."))
            case .undo:
                undo()
            case .stop:
                stop()
            }
        }
        if project, let report { renderOffice(report, save: true, selection: selection, continuing: previousSource) }
        if p.commands.isEmpty, say == nil { say = Notice(text: L("已经是这样了，不需要再做什么。", "Already done.")) }
        if let say { notice = say }
    }

    /// 刚画完。下一句「改成蓝色」「撤销」说的就是它。
    func sketched(_ what: String) {
        turnNotes.append(what)
        drawing = !pad.isEmpty
        (context.drawing, context.sketched) = (drawing, drawing)
    }

    public func eraseDrawing() {
        pad.erase()
        drawing = false
        (context.drawing, context.sketched) = (false, false)
    }

    // MARK: 前情

    /// 把刚过去的一轮记进前情，下一句才接得上。只在本机内存里；要发给模型时，和别的内容一样先征得同意。
    /// 可以重复调用，每一轮只记一次。
    func rememberTurn() {
        guard let said = turnText else { return }
        turnText = nil
        defer { turnNotes = [] }
        // 表单里填的内容只在本机，连说过什么也不留。读过附件的那几句也不留：
        // 换了话题，文件名和里面的内容都不该跟着出去。
        guard interaction != .form, conversationFiles.isEmpty else { return }
        let did = current.filter { $0.status == .verified && !["save", "read", "trash"].contains($0.verb) }.map(\.title) + turnNotes
        var reply = ""
        if materials.isEmpty {
            reply = question?.text ?? answer?.text ?? ""
            if reply.isEmpty, did.isEmpty, let n = notice, n.kind != .info { reply = n.text }
        }
        _ = try? brain.call("remember", ["said": said, "did": did, "reply": reply, "told": talking])
    }

    /// 新任务，或者材料被收回：说过的话一并忘掉。
    func forgetTalk() {
        (turnText, turnNotes) = (nil, [])
        _ = try? brain.call("forgetTalk")
    }

    /// 离开上文就没有意义的话，不能当成一套做法学下来。
    static func leans(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["它", "这个", "那个", "这首", "那首", "刚才", "刚刚", "上面", "上一", "下一", "再来", "再", "还是", "换成", "改成", "继续", "第二", "第三", "另一"].contains { t.contains($0) }
            || t.split(whereSeparator: { !$0.isLetter }).contains { ["it", "that", "this", "them", "again", "instead", "another", "same", "next", "previous"].contains($0) }
    }

    static func menuTitle(_ command: String) -> String {
        switch command {
        case "close_tab": L("关闭标签页", "Close Tab")
        case "close_window": L("关闭窗口", "Close Window")
        case "new_tab": L("新建标签页", "New Tab")
        case "next_tab": L("下一个标签页", "Next Tab")
        case "prev_tab": L("上一个标签页", "Previous Tab")
        case "back": L("返回", "Back")
        case "forward": L("前进", "Forward")
        case "reload": L("刷新", "Reload")
        case "zoom_in": L("放大", "Zoom In")
        case "zoom_out": L("缩小", "Zoom Out")
        case "zoom_reset": L("实际大小", "Actual Size")
        case "minimize": L("最小化", "Minimize")
        default: command
        }
    }

    @discardableResult
    func open(_ id: String, _ name: String) -> String {
        context.chosen.append(id)
        return propose("open_app", target: Target(kind: "app", label: name, appId: id), effect: EffectID.equals([("app:\(id)", "visible")]), title: L("打开\(name)", "Open \(name)"), appId: id)
    }

    /// 正常退出，和菜单里的「退出」一样：没保存的内容由应用自己拦下来问。返回要告诉用户的话。
    @discardableResult
    func quit(_ id: String, _ name: String) -> Notice? {
        let front = actuator.workingApp
        let id = id.isEmpty ? front?.bundleIdentifier ?? "" : id
        let name = name.isEmpty ? front?.localizedName ?? L("这个应用", "this app") : name
        guard !id.isEmpty else { return Notice(kind: .attention, text: L("不知道要退出哪个应用。说出它的名字就行。", "Which app would you like to quit?")) }
        if id == Bundle.main.bundleIdentifier { NSApp.terminate(nil); return nil }
        if id == "com.apple.finder" { return Notice(text: L("访达是系统的一部分，退不掉。", "Finder is part of macOS and stays open.")) }
        context.chosen.removeAll { $0 == id }
        guard Actuator.running(id) != nil else { return Notice(text: L("\(name)本来就没有开着。", "\(name) isn’t running.")) }
        propose("quit_app", target: Target(kind: "app", label: name, appId: id), effect: EffectID.equals([("app:\(id)", "absent")]), title: L("退出\(name)", "Quit \(name)"), appId: id)
        return nil
    }

    private static func onBilibili(_ app: NSRunningApplication) -> Bool {
        let t: String = AX.window(app.processIdentifier).flatMap { AX.attr($0, kAXTitleAttribute) } ?? ""
        return t.contains("哔哩哔哩") || t.lowercased().contains("bilibili")
    }

    func launch(_ url: String, app: String?, title: String) {
        let browser = app ?? NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap { Bundle(url: $0)?.bundleIdentifier }
        propose("launch_url", target: Target(kind: "url", ref: url, appId: browser), effect: EffectID.equals([("document", "matched")]), title: title, appId: browser)
    }

    /// 系统还没让扶摇碰这个应用：说清楚是哪一个，停下来等用户。
    func barred(_ app: NSRunningApplication, _ what: String) {
        let name = app.localizedName ?? L("这个应用", "this app")
        let how = AX.perApp ? L("只开放它就够，不用交出整台 Mac。", "You can allow access to just this app.") : L("扶摇只用它读控件、点按和输入。", "FuYao uses access to read controls, click and type.")
        notice = Notice(kind: .attention, text: L("\(what)要操作「\(name)」，系统需要你先同意。\(how)", "\(what) requires permission to control \(name). \(how)"), access: Access(id: app.bundleIdentifier, name: name))
    }

    /// 刚刚拿到了许可，那句提醒就该撤下。
    public func granted() { if let a = notice?.access, AX.may(a.id) { notice = nil } }

    /// 改窗口的大小和位置。按窗口自己的外框核实，内容变没变不算。
    @discardableResult
    func arrange(_ how: WindowLayout, by: String = "fastpath") -> String? {
        guard let app = actuator.workingApp else {
            notice = Notice(kind: .attention, text: L("不知道要调哪个窗口。先切到它，再唤起扶摇。", "Switch to the window you want to resize, then bring up FuYao."))
            return nil
        }
        guard AX.may(app.bundleIdentifier) else { barred(app, L("「\(how.title)」", "“\(how.title)”")); return nil }
        return propose("arrange_window", target: Target(kind: "window", appId: app.bundleIdentifier), params: ["how": how.rawValue],
                       effect: EffectID.equals([("back:window", "yes")]), title: how.title, appId: app.bundleIdentifier, by: by)
    }

    func semantic(_ verb: String, label: String?, params: [String: String], title: String, unless: (NSRunningApplication) -> String? = { _ in nil }) {
        guard let app = actuator.workingApp else {
            notice = Notice(kind: .attention, text: L("不知道该操作哪个应用。先切到它，再唤起扶摇。", "Switch to the app you want to control, then bring up FuYao."))
            return
        }
        guard AX.may(app.bundleIdentifier) else { return barred(app, L("「\(title)」", "“\(title)”")) }
        if let why = unless(app) { notice = Notice(kind: .ask, text: why); return }
        let id = verb == "type" ? "text:focused" : "ui:\(app.processIdentifier)"
        let goal = verb == "type" ? "present" : "changed"
        propose(verb, target: Target(kind: "app", label: label, appId: app.bundleIdentifier), params: params,
                effect: EffectID.equals([(id, goal)]), title: title, appId: app.bundleIdentifier)
    }

    private func trash(count: Int?) {
        guard !materials.isEmpty else {
            notice = Notice(kind: .ask, text: L("请添加要移走的文件，再说一次。", "Attach the files to move, then repeat your request."))
            return
        }
        let total = materials.count
        if let count, count != total {
            notice = Notice(kind: .attention, text: L("你说的是 \(count) 份，当前有 \(total) 份附件。文件都没动。",
                "You asked for \(count), but \(total) files are attached. Nothing moved."))
            return
        }
        let names = L("\(total) 个文件", total == 1 ? "1 file" : "\(total) files")
        let plan = FileEffects(checking: materials, trash: true)
        let id = propose("trash", target: Target(kind: "file", label: names),
                         effect: plan.goal, title: L("把 \(names)移到废纸篓", "Move \(names) to the Trash"), appId: nil, files: plan)
        trashed[id] = materials
    }

    /// 材料优先用拖进来的，其次用访达里选中的。范围只到这些文件为止。
    func gather(_ kind: Sample) -> Bool {
        if !materials.isEmpty { return true }
        let what = kind == .quotes ? L("报价单", "quotes") : L("会议记录", "meeting notes")
        notice = Notice(kind: .ask, text: L("要看哪几份\(what)？把文件拖到这里，或在访达里选中后再说一次。", "Drop the \(what) here, or select them in Finder and ask again."), offersSample: kind)
        return false
    }

    /// 只覆盖自己写过、且之后没人动过的那份文件；否则另起一个名字。
    func destination(_ name: String, reuse: Bool = true, beside original: URL? = nil, useDefaultAttachment: Bool = true) -> URL {
        let anchor = original ?? (useDefaultAttachment ? materials.first?.url : nil)
        return Self.availableDestination(name, beside: anchor, reusable: reuse ? output : nil, original: savedHash)
    }

    nonisolated static func availableDestination(_ name: String, beside anchor: URL?, reusable: URL?, original: String?) -> URL {
        if let reusable, reusable.lastPathComponent.hasPrefix(String(name.prefix(4))), MaterialFile.hashOnDisk(reusable.path) == original { return reusable }
        let fm = FileManager.default
        var dir = anchor?.deletingLastPathComponent() ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if !fm.isWritableFile(atPath: dir.path) { dir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = dir.appending(path: name), n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appending(path: "\(stem) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: 与核心往来

    func begin(_ text: String, source: String, newTurn: Bool = true, submittedAt: Double = Ledger.now) {
        interruptHands()
        if newTurn {
            rememberTurn()
            turnText = text
            context.sketched = false
            menusRead = nil
        }
        cancelReport()
        if taskId == nil {
            let id = UUID().uuidString
            taskId = id
            ledger.begin(id)
            obsSeq = 0
            send(["type": "startControl", "taskId": id, "version": 3, "ts": UInt64(Ledger.now)])
        }
        checkingStop = nil
        goalVerified = nil
        report = nil
        if newTurn {
            reportReading = nil
            spokenReportTurn = nil
            turn += 1
            reading = nil
            copyAcknowledgement = nil
            notice = nil
            confirmation = nil
        }
        ledger.log("transcript_final", ["stable": true, "chars": text.count])
        send(["type": "userInput", "taskId": taskId!, "input": ["text": text, "source": source, "ts": UInt64(Ledger.now)]], submittedAt: submittedAt)
        // 有动作在途时不推泛用观察，避免拿不相干的画面去核验它们。
        if obsSeq == 0 || !acting {
            obsSeq += 1
            worldSeq = obsSeq
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
            send(["type": "observation", "taskId": taskId!, "observation": observation([:], app: front)])
        }
    }

    /// Non-desktop operations have no AX object. Do not invent a window or a
    /// focused control for a file, URL or application launch.
    func seenEnvironment() {
        guard let taskId, !acting else { return }
        obsSeq += 1
        worldSeq = obsSeq
        send(["type":"observation", "taskId":taskId,
              "observation": observation([:], app: actuator.workingApp?.bundleIdentifier ?? "unknown")])
    }

    func observation(_ values: [String: String], app: String = "platform", sample: SceneSample? = nil,
                     node: [String:Any]? = nil) -> [String: Any] {
        HostObservation.make(seq: obsSeq, app: app, sample: sample, values: values, node: node, now: UInt64(Ledger.now))
    }

    private func desktopObservation(_ binding: Actuator.Binding, _ live: SceneAnchor, _ target: Target) -> [String:Any] {
        obsSeq += 1
        worldSeq = obsSeq
        return observation([:], app: binding.appKey, sample: live.sample, node: binding.node(for: target))
    }

    @discardableResult
    func propose(_ verb: String, target: Target, params: [String: String] = [:], effect: String, title: String, appId: String?, payload: Data? = nil, files: FileEffects? = nil, by: String = "fastpath", observed: Actuator.Binding? = nil, source: SceneSample? = nil) -> String {
        recentTarget = nil
        nextId += 1
        let id = String(format: "a%04d", nextId)
        steps.append(Step(id: id, turn: turn, verb: verb, title: title, appId: appId))
        let params = actuator.prepare(id, target: target, verb: verb, params: params, observed: observed, source: source)
        actuator.fileEffects[id] = files
        if let payload { actuator.payloads[id] = payload; actuator.originals[id] = "absent" }
        ledger.log("intent_emitted", ["action_id": id, "provider": by])
        var t: [String: Any] = ["kind": target.kind]
        t["ref"] = target.ref
        t["label"] = target.label
        t["role"] = target.role
        t["appId"] = target.appId
        func failed(_ note: String, changed: Bool = false) {
            edit(id) { step in
                step.status = .failed
                step.note = note
                if changed { step.slipped = .changed }
            }
            actuator.releaseChecks(id, committed: false)
            ledger.trace("scene_compared", ["action_id":id, "outcome":"mismatch"])
        }
        var event: [String:Any] = ["type":"proposal", "taskId":taskId ?? ""]
        if Actuator.semanticVerbs.contains(verb) || ["element","point","window","selection"].contains(target.kind) {
            guard let binding = actuator.bindings[id],
                  target.appId == nil || target.appId == binding.appKey,
                  let live = binding.sample(allowValueChange: verb == "undo") else {
                failed(L("原来的对象已变化，请重新查看。", "The original target changed. Check again."), changed: true)
                return id
            }
            t["appId"] = binding.appKey
            event["type"] = "sceneProposal"
            event["observation"] = desktopObservation(binding,live,target)
            event["binding"] = ["source":binding.source.json, "live":live.json]
            ledger.trace("scene_compared", ["action_id":id, "outcome":"matched",
                                           "ms":max(0, Ledger.now - Double(binding.source.sample.capturedAt))])
        }
        event["intent"] = [
            "id": id, "taskId": taskId ?? "", "instrRev": rev, "verb": verb, "target": t, "params": params,
            "expectedEffect": effect, "basis": ["obsSeq": worldSeq, "instrRev": rev],
        ] as [String: Any]
        event["ts"] = UInt64(Ledger.now)
        if !send(event) { failed(L("这一步没有通过本机检查。", "Local checks failed for this step.")) }
        return id
    }

    func claim() {
        guard let taskId else { return }
        send(["type": "claim", "taskId": taskId, "instrRev": rev, "ts": UInt64(Ledger.now)])
    }

    @discardableResult
    func send(_ event: [String: Any], submittedAt: Double? = nil) -> Bool {
        do {
            for c in try core.submit(event) {
                if let submittedAt, case .revision(let id) = c {
                    if let taskId { deliveryGate.arm(taskId, revision:id) }
                    ledger.beginRevision(id, submittedAt: submittedAt)
                    #if DEBUG || FUYAO_DEV
                    ledger.trace("wait_policy", ["policy": VerifiedTarget.policy])
                    ledger.trace("finish_policy", ["policy": planFinish.rawValue])
                    #endif
                }
                handle(c)
            }
            persist()
            return true
        } catch {
            notice = Notice(kind: .attention, text: L("这一步没有通过检查：\(error.localizedDescription)", "Couldn’t run this step. \(error.localizedDescription)"))
            return false
        }
    }

    func show(_ items: [String], for id: String) {
        if confirmation?.core.actionId == id { confirmation?.items = items }
    }

    func edit(_ id: String, _ change: (inout Step) -> Void) {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
        change(&steps[i])
        let step = steps[i]
        if step.status != .running && step.status != .waiting, let listeners = waiters.removeValue(forKey: id) {
            for c in listeners.values { c.resume(returning: step) }
        }
    }

    /// No polling while waiting for someone to answer a confirmation.
    func settled(_ id: String) async throws -> Step {
        let token = UUID()
        let value: Step = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let step = steps.last(where: { $0.id == id }) else { throw CancellationError() }
            if step.status != .running && step.status != .waiting { return step }
            return try await withCheckedThrowingContinuation { c in waiters[id, default: [:]][token] = c }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters[id]?.removeValue(forKey: token)?.resume(throwing: CancellationError())
                if self?.waiters[id]?.isEmpty == true { self?.waiters[id] = nil }
            }
        }
        try Task.checkCancellation()
        return value
    }

    func handle(_ c: CoreCommand) {
        switch c {
        case .revision(let r):
            rev = r
        case .gate(let g):
            risk[g.actionId] = g.riskClass
            ledger.log("gate_decided", ["action_id": g.actionId, "outcome": g.outcome, "cancelled": g.reasonCode == "cancelled"])
            if g.outcome == "deny" || g.outcome == "rebind" {
                edit(g.actionId) { $0.status = .failed; $0.note = g.reason }
                actuator.releaseChecks(g.actionId, committed: false)
                pendingVersions[g.actionId] = nil
                risk[g.actionId] = nil
            }
        case .confirm(let c):
            guard let s = steps.first(where: { $0.id == c.actionId }) else { return }
            if ["click", "press_key", "invoke_menu"].contains(s.verb), let app = actuator.workingApp {
                let check = Actuator.Approval(app)
                approvalChecks[s.id] = check
                confirmItems[s.id] = check.summary
            }
            let loss = risk[s.id] == "destructive" || s.verb == "trash"
            let sole = s.verb == "trash" && materials.count == 1 ? materials[0].name : nil
            ledger.trace("wait_begin", ["action_id": c.actionId])
            confirmation = Confirmation(
                title: sole.map { L("把「\($0)」移到废纸篓？", "Move “\($0)” to the Trash?") } ?? s.title + L("？", "?"),
                detail: s.verb == "trash" ? L("可从废纸篓恢复。", "You can recover these files from the Trash.")
                    : loss ? L("这一步可能会丢东西，先看清楚再点。", "This could delete data. Review the target first.")
                    : L("看一下对象和内容，点确认就会马上执行。", "Check the target and content. This action runs as soon as you confirm."),
                items: sole != nil ? [] : s.verb == "trash" ? materials.map(\.name) : confirmItems[s.id] ?? [apps[s.appId ?? ""]?.name].compactMap { $0 },
                action: s.verb == "trash" ? L("移到废纸篓", "Move to Trash") : L("确认执行", "Confirm"), destructive: loss, core: c
            )
        case .dispatch(let d):
            dispatches[d.actionId] = d
            edit(d.actionId) { $0.status = .running; $0.began = Ledger.now }
            ledger.dispatched(d.actionId, correlation: d.corrId)
            // A cancelled action must finish releasing its input before another
            // writer runs, including across reset or a new instruction.
            let previous = writer
            let next = Task<Void,Never> { [weak self, stops] in
                await previous?.value
                await self?.execute(d, stops)
            }
            writer = next
            executing[d.actionId] = next
        case .timer(let id, let at):
            let task = taskId
            deadlines[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(max(0, at - Ledger.now)))
                guard !Task.isCancelled, let self, task == self.taskId, let task else { return }
                self.deadlines.removeValue(forKey: id)
                self.send(["type": "timerFired", "taskId": task, "timer": ["timerId": id, "ts": UInt64(Ledger.now)]])
            }
        case .settled(let s):
            settle(s)
            announceReportIfReady()
        case .report(let r):
            for item in r.needsReview where item.detail == "timeout" && item.reasonCode == "cancelled" {
                ledger.trace("cancelled_timeout", ["action_id": item.actionId])
            }
            var assessed = r
            assessed.goalVerified = goalVerified
            report = assessed
            ledger.log("task_report", [
                "verified": r.verified, "needs_review": r.needsReview.map(\.actionId), "failed_or_unexecuted": r.failedOrUnexecuted.map(\.actionId),
            ])
        case .cancel, .other:
            break
        }
    }

    func settle(_ s: CoreCommand.Settled) {
        let d = dispatches[s.actionId]
        let light = risk[s.actionId] == "navigate"
        risk[s.actionId] = nil
        executing.removeValue(forKey: s.actionId)?.cancel()
        approvalChecks.removeValue(forKey: s.actionId)
        confirmItems.removeValue(forKey: s.actionId)
        actuator.releaseChecks(s.actionId, committed: s.status == "committed")
        edit(s.actionId) { step in
            step.undoable = s.undoable
            step.light = light
            if step.elapsed == nil { step.elapsed = Ledger.now - step.began }
            switch s.status {
            case "committed": step.status = s.undoneBy == nil ? .verified : .undone
            case "needs_review", "uncertain":
                step.status = .review
                if !step.blockedClick { step.note = Self.review(d) }
            case "aborted":
                step.status = s.requiresNewTarget ? .failed : .stopped
                step.note = s.stopNote
            default:
                step.status = skipped.contains(s.actionId) ? .stopped : .failed
                if step.note.isEmpty { step.note = L("检查没有通过", "Couldn’t verify the result") }
            }
        }
        switch s.status {
        case "committed": ledger.log("observation_verified", ["action_id": s.actionId, "evidence": "readback"])
        case "needs_review", "uncertain": ledger.log("action_needs_review", ["action_id": s.actionId, "reason": s.reasonCode ?? ""])
        case "failed": ledger.log("effect_failed", ["action_id": s.actionId])
        case "aborted" where d?.permit != nil: ledger.trace("control_aborted", ["action_id":s.actionId])
        default: break
        }
        if let checkingStop, !acting { announceInterruption(checkingStop) }
        let next = pendingVersions.removeValue(forKey: s.actionId)
        guard s.status == "committed", let d else {
            trashed[s.actionId] = nil
            return
        }
        guard s.undoneBy == nil else { return }
        if var next {
            if let read = next.verifiedBy {
                guard d.verb == "read", read == s.actionId,
                      version?.actionId == next.actionId, next.office?.matches(materials) == true else { return }
            } else {
                previous[s.actionId] = version
            }
            let view = next.report
            next.report = nil
            version = next
            (output, savedHash) = (next.output, next.hash)
            if next.sheet != nil { lastForm = nil }
            if let view, next.office?.matches(materials) == true { presentOffice(view) }
            else { clearOfficeView() }
        }
        if d.verb == "trash", let originals = trashed[s.actionId] { materials.removeAll { originals.contains($0) } }
        if d.verb == "undo", let original = d.params["actionId"], let o = dispatches[original] {
            if o.verb == "trash", let restored = trashed.removeValue(forKey: original) {
                materials += restored.filter { !materials.contains($0) }
            }
            if o.verb == "open_app" || o.verb == "quit_app" { context.chosen.removeAll { $0 == o.target.appId } }
            if o.verb == "save" {
                if current.contains(where: { $0.id == s.actionId }) {
                    let wasCopy = version?.actionId == original && version?.sheet != nil
                    notice = Notice(text: wasCopy
                        ? L("填写已撤销，副本已移到废纸篓。", "Fill undone. The copy is in the Trash.")
                        : L("文件更改已撤销。", "File changes undone."))
                }
                let prior = previous.removeValue(forKey: original)
                // Undoing an earlier, independent copy must not replace a
                // later receipt or resurrect a deleted file on the next undo.
                for key in previous.compactMap({ $0.value.actionId == original ? $0.key : nil }) {
                    previous[key] = prior
                }
                guard version?.actionId == original else { return }
                version = prior
                (output, savedHash) = (version?.output, version?.hash)
                clearOfficeView()
                refreshReport()
            }
        }
    }

    private static func review(_ d: CoreCommand.Dispatch?) -> String {
        guard let d else { return L("没看到结果", "Result unverified") }
        if d.verb == "open_app", let id = d.target.appId {
            return Actuator.state(ofApp: id) == "running" ? L("已启动，但没看到窗口", "Started, but no window appeared") : L("没等到它启动完成", "The app took too long to start")
        }
        if d.verb == "click" { return L("点击已发出，没能核实目标的响应。请检查结果。", "Click sent. Check the result, as the target’s response could not be verified.") }
        if d.verb == "launch_url" { return L("没能核对浏览器当前的网址，请检查页面。", "Couldn’t verify the browser’s current URL. Check the page.") }
        if d.verb == "quit_app" { return L("它还开着，可能在等你决定要不要保存", "Still open. Check for a save prompt.") }
        return d.verb == "undo" ? L("还没看到结果，请看一眼", "The action is still pending. Check the result.") : L("已执行，但没看到变化", "Sent the action, but saw no change")
    }

    func execute(_ d: CoreCommand.Dispatch, _ epoch: Int) async {
        guard let taskId, dispatches[d.actionId]?.corrId == d.corrId,
              steps.first(where: { $0.id == d.actionId })?.status == .running else { return }
        var delivery: Delivery?
        var receipt: [String: Any] = ["corrId": d.corrId, "actionId": d.actionId]
        do {
            guard epoch == stops, !Task.isCancelled,
                  let permit = d.permit, permit.matches(d), permit.taskId == taskId, permit.instrRev == rev,
                  UInt64(Ledger.now) < permit.expiresAt else { throw CancellationError() }
            if let anchor = permit.anchor {
                guard let binding = actuator.bindings[d.actionId], binding.source.objectId == anchor.objectId,
                      binding.window.identity.instance == anchor.sample.instance,
                      binding.window.identity.localKey == anchor.sample.windowId else { throw AX.Failure.changed }
            }
            guard core.claim(d, at: UInt64(Ledger.now)) else { throw AX.Failure.changed }
            ledger.trace("control_claimed", ["action_id": d.actionId])
            let work = Delivery(gate:deliveryGate,permit:permit) { [weak self] way in
                guard let self, self.stops == epoch, self.rev == permit.instrRev, self.taskId == taskId,
                      self.dispatches[d.actionId]?.corrId == d.corrId else { return false }
                return self.actuator.canPost(way, for:d)
            }
            delivery = work
            let out = try await ledger.withDeliveryTrace(d.actionId) {
                try await work.run {
                    defer { actuator.giveBack() }
                    return try await actuator.perform(d, approval: approvalChecks[d.actionId],
                                                      reversible: risk[d.actionId] == "reversible")
                }
            }
            // AX can acknowledge a press without exposing its result.
            // Avoid waiting for a predicate that cannot be observed.
            receipt["status"] = out.unobservable ? "uncertain" : "accepted"
            if out.unobservable { ledger.trace("click_witness", ["action_id":d.actionId, "outcome":"absent"]) }
            receipt["undoKind"] = out.undoKind
            if let n = out.detail { edit(d.actionId) { $0.note = n } }
            // 动作的种类、控件的种类和用的办法，没有名字也没有内容。
            ledger.log("platform_accepted", ["action_id": d.actionId, "verb": d.verb, "role": d.target.role ?? "", "way": out.way])
        } catch {
            // 动过一部分才失败，就是结果未知，不当作没发生。
            guard taskId == self.taskId, dispatches[d.actionId]?.corrId == d.corrId else { return }
            let partly = actuator.before[d.actionId] != nil || actuator.started.contains(d.actionId)
                || delivery?.submitted == true
            if error is CancellationError, !partly { skipped.insert(d.actionId) }
            receipt["status"] = partly ? "uncertain" : "rejected"
            receipt["detail"] = String(describing: type(of: error))
            edit(d.actionId) { step in
                if case AX.Failure.unverifiedPoint = error { step.blockedClick = true }
                if !partly, let f = error as? AX.Failure, f.passing { step.slipped = step.blockedClick ? .covered : .changed }
                if partly { step.note = L("操作已发出一部分，请核对结果。", "Part of the action was sent. Check the result.") }
                else if error is CancellationError { step.note = L("叫停时还没动手，没有执行", "Stopped before taking action") }
                else { step.note = error.localizedDescription }
            }
            ledger.log("platform_rejected", ["action_id": d.actionId, "status": partly ? "uncertain" : "rejected"])
        }
        receipt["ts"] = UInt64(Ledger.now)
        guard taskId == self.taskId, dispatches[d.actionId]?.corrId == d.corrId else { return }
        executing.removeValue(forKey: d.actionId)
        send(["type": "platformReceipt", "taskId": taskId, "receipt": receipt])
        guard receipt["status"] as? String == "accepted" else { return }
        // 已交给系统的动作仍要核实，避免已取消的 Task 在 sleep 时空转。
        Task { [weak self] in await self?.verify(d, taskId) }
    }

    /// 观察栅栏：等到真实状态与期望一致再交证据。文件类结果是即时的，读一次就交，由核心判对错。
    func verify(_ d: CoreCommand.Dispatch, _ task: String) async {
        let goal = EffectID.pairs(in: d.expectedEffect)
        let instant = d.verb == "read" || d.verb == "save"
        while task == taskId, steps.first(where: { $0.id == d.actionId })?.status == .running {
            let began = UInt64(Ledger.now)
            ledger.trace("readback_begin", ["action_id": d.actionId])
            let seen = await actuator.evidence(for: d)
            ledger.trace("readback_end", ["action_id": d.actionId])
            guard task == taskId, dispatches[d.actionId]?.corrId == d.corrId,
                  steps.first(where: { $0.id == d.actionId })?.status == .running else { return }
            if instant || (!goal.isEmpty && goal.allSatisfy { seen[$0.0] == $0.1 }) {
                var event: [String:Any] = ["type":"effectSignal","taskId":task]
                var sample: SceneSample?
                var verifiedTarget: VerifiedTarget?
                var app = "platform"
                if let permit = d.permit, let anchor = permit.anchor {
                    guard let binding = actuator.bindings[d.actionId],
                          let proof = binding.sample(allowValueChange: true, since: began),
                          proof.objectId == anchor.objectId else {
                        ledger.trace("scene_compared", ["action_id":d.actionId, "outcome":"mismatch"])
                        // The effect may exist in an inaccessible or different window.
                        // Leave the existing review deadline in force and never retry a write.
                        return
                    }
                    event["type"] = "sceneEffect"
                    event["anchor"] = proof.json
                    event["instrRev"] = permit.instrRev
                    event["corrId"] = d.corrId
                    sample = proof.sample
                    verifiedTarget = VerifiedTarget(d,binding:binding,proof:proof,stops:stops)
                    app = binding.appKey
                }
                obsSeq += 1
                ledger.log("perception_event", ["source": "readback"])
                ledger.log("context_ingested", ["obs_seq": obsSeq])
                let observed = observation(seen, app: app, sample: sample)
                event["signal"] = [
                    "actionId": d.actionId, "kind": "value_readback", "observed": observed,
                    "violated": false, "ts": UInt64(Ledger.now),
                ] as [String: Any]
                if send(event), let sample, steps.last?.id == d.actionId,
                   steps.last?.status == .verified, !acting, let permit = d.permit,
                   permit.taskId == taskId, permit.instrRev == rev {
                    edit(d.actionId) { $0.verifiedSample = sample }
                    if let verifiedTarget, verifiedTarget.scope.accepts(task:taskId,revision:rev,stops:stops) {
                        recentTarget = verifiedTarget
                    }
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: 崩溃恢复

    /// Recovery never replays an action. The count is enough to warn after a crash.
    /// The old snapshot could contain dictated text, file names and full tool inputs.
    private struct RecoveryMarker: Codable { let pending: Int }

    func persist() {
        guard let inflight else { return }
        let count = steps.lazy.filter { $0.status == .running }.count
        guard count != lastPending else { return }
        do {
            if count > 0 {
                try JSONEncoder().encode(RecoveryMarker(pending: count)).write(to: inflight, options: .atomic)
            } else if FileManager.default.fileExists(atPath: inflight.path) {
                try FileManager.default.removeItem(at: inflight)
            }
            lastPending = count
        } catch { ledger.log("recovery_unavailable") }
    }

    func recover() {
        guard let inflight, FileManager.default.fileExists(atPath: inflight.path) else { return }
        defer { try? FileManager.default.removeItem(at: inflight) }
        // A legacy snapshot might be large or contain sensitive text. Discard it unopened.
        let marker = (try? MaterialFile.read(inflight, limit: 128)).flatMap { try? JSONDecoder().decode(RecoveryMarker.self, from: $0) }
        let remaining = marker.map { L("\($0.pending) 步", $0.pending == 1 ? "1 step" : "\($0.pending) steps") } ?? L("步骤", "some steps")
        notice = Notice(kind: .attention, text: L("上次退出时还有\(remaining)未核实。请检查结果，扶摇没有重试。", "FuYao couldn’t verify \(remaining) before quitting. Check the result. Nothing was retried."))
    }
}

/// 访达当前选中的文件。首次使用时系统会询问是否允许。
private actor FinderSelection {
    static let shared = FinderSelection()
    /// AppleScript calls are serialized off the UI thread. The script is a
    /// constant. Neither user input nor model output can alter it.
    func read() throws -> [URL] {
        try Task.checkCancellation()
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty == false else { return [] }
        let src = """
        with timeout of 3 seconds
        tell application "Finder"
            set out to {}
            repeat with f in (selection as alias list)
                set end of out to POSIX path of f
            end repeat
            return out
        end tell
        end timeout
        """
        var err: NSDictionary?
        guard let list = NSAppleScript(source: src)?.executeAndReturnError(&err) else {
            if (err?[NSAppleScript.errorNumber] as? Int) == -1743 {
                throw Brain.Refusal(text: L("访达未允许读取所选文件。可以说“添加文件”手动选择。", "Finder access is off. Say “attach files” to choose documents."))
            }
            throw Brain.Refusal(text: L("没能读取访达的选择。请说“添加文件”，或把文件拖进来。", "Couldn’t read the Finder selection. Say “attach files” or drop files here."))
        }
        guard list.numberOfItems > 0 else { return [] }
        try Task.checkCancellation()
        return try (1...list.numberOfItems).map { n in
            guard let path = list.atIndex(n)?.stringValue, path.hasPrefix("/"), !path.hasSuffix("/") else {
                throw Brain.Refusal(text: L("请选择文件，不要包含文件夹。", "Select files only, without folders."))
            }
            return URL(filePath: path)
        }
    }
}
