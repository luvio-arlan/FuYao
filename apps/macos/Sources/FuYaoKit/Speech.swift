import AVFoundation
import Speech

/// 本机流式转写。识别模型在设备上运行，音频只存在于内存缓冲。
@MainActor
public final class Dictation {
    public enum Failure: LocalizedError {
        case micDenied, noModel, unavailable, unsupported, overflow, inputChanged, signalLost, unclear
        public var errorDescription: String? {
            switch self {
            case .unclear: L("没听清这句话。再说一次。", "I couldn’t make out that sentence. Say it again.")
            case .micDenied: L("请在系统设置里允许使用麦克风。", "Allow microphone access in System Settings.")
            case .noModel: L("请在扶摇的语音设置里下载识别语言。", "Download the spoken language in FuYao’s Voice settings.")
            case .unsupported: L("这台 Mac 不支持该语言的离线识别。", "On-device recognition for this language isn’t available on this Mac.")
            case .unavailable: L("麦克风不可用，你可以继续打字。", "The microphone is unavailable. You can keep typing.")
            case .inputChanged: L("换了音频设备，麦克风没能接上。请再打开一次。", "The audio device changed and the microphone didn’t reconnect. Turn it on again.")
            case .signalLost: L("刚才的声音不完整，再说一次。", "Part of the audio was lost. Say it again.")
            case .overflow: L("识别慢了一步，再说一次。", "Dictation fell behind. Say it again.")
            }
        }
    }

    public var onPartial: ((String) -> Void)?
    public var onFinal: ((String) -> Void)?
    public var onLevel: ((Float) -> Void)?
    public private(set) var live = false
    var onFault: ((Error) -> Void)?
    private var generation: UInt64 = 0
    private var closingTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    #if DEBUG
    var inspectInput: ((String) -> Void)?
    #endif
    private var lastMeter = -1.0
    private var lastPartial = ""
    private var pause = 0.55

    var onInterrupt: (() -> Void)?
    private var boundary = SpeechBoundary()
    private var interruptionSent = false
    private var barrierTask: Task<Void, Never>?
    // The audio callback can be ahead of the main queue when a prompt opens.
    // Each capture owns its clock so a dismantled tap cannot advance a new one.
    private var captured = InputTimeline()
    private var recordedThrough: Double { max(clock, captured.seconds) }

    func playback(_ playing: Bool) {
        guard playing != boundary.playing else { return }
        boundary.playback(playing, at: recordedThrough)
        if playing { interruptionSent = false }
        separateUtterances()
    }

    /// 待命时安静下来就不再喂识别器，有声音立刻接上，前半秒也不丢。
    private var dozing = false
    func doze(_ on: Bool) {
        dozing = on
        captured.doze(on)
    }

    func newQuestion() {
        guard live else { return }
        boundary.newQuestion(at: recordedThrough)
        separateUtterances()
    }

    private func separateUtterances() {
        guard live, let analyzer else { return }
        closingTask?.cancel()
        stuck?.cancel()
        (settled, volatile, lastPartial) = ("", "", "")
        (excerpt, damaged) = (SpeechExcerpt(), false)
        (spoke, voiced, closing) = (false, false, false)
        onLevel?(0)
        barrierTask?.cancel()
        guard !boundary.playing, boundary.resume > 0 else { return }
        // finalize(through:) may await future samples. The reader checks the
        // same timestamp even if the task completes late or is cancelled.
        let time = CMTime(seconds: boundary.resume, preferredTimescale: 48000)
        barrierTask = Task { try? await analyzer.finalize(through: time) }
    }

    private let engine = AVAudioEngine()
    /// 装过监听才去拆。没开过麦克风时碰一下输入端，系统也会当成要用麦克风。
    private var tapped = false
    private var deviceObserver: NSObjectProtocol?
    private var firstPacket: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<Void, Never>?
    private var stuck: Task<Void, Never>?
    // 断句看声音本身，不看识别器多久没吐字：它每秒才吐一批，照着它断会把长句切碎。
    private var clock = 0.0
    private var lastVoice = 0.0
    private var loudness = Loudness()
    /// 开麦以后一直没听到像人声的声音时提醒一次，别让人对着没反应的麦克风说话。
    public var onFaint: (() -> Void)?
    private var faintSent = false
    private var spoke = false
    /// 上次断句以后有没有真的听到人声。没有的话，识别器吐出来的字都是安静里的幻听。
    private var voiced = false
    private var closing = false
    private var settled = ""
    private var volatile = ""
    private var retryLocale: Locale?
    private var damaged = false
    private var excerpt = SpeechExcerpt()
    /// 已提交到的音频时刻；更早的识别结果不再理会。
    private var committed = CMTime.zero
    private var heardUntil = CMTime.zero

    private let selection: SpeechAssets.Selection

    public init() { selection = .automatic }

    /// Exercise either local backend against the same recordings.
    init(selection: SpeechAssets.Selection) { self.selection = selection }

    /// `hints`：应用名、供应商名等，提高专名识别率。只在本机使用。
    public func start(hints: [String], language: AppLanguage = .chinese, pause: Double = 0.55) async throws {
        guard !live else { return }
        let token = begin(pause)
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Failure.micDenied }
            try verify(token)
            let format = try await prepare(hints: hints, language: language, token: token)
            try verify(token)
            let input = engine.inputNode
            let native = input.outputFormat(forBus: 0)
            let tap = try audioCallback(native, format, token)
            try Self.install(tap, on: input, format: native)
            tapped = true
            engine.prepare()
            try engine.start()
            live = true
            observeInput(native: native, token: token)
        } catch {
            if generation == token { finish(keep: false) }
            throw error
        }
    }

    private func audioCallback(_ native: AVAudioFormat, _ format: AVAudioFormat, _ token: UInt64) throws -> Tap {
        guard let feed else { throw Failure.unavailable }
        return try Self.makeTap(from: native, to: format, feed: feed, captured: captured) { [weak self, captured] _ in
            guard captured.requestDrain() else { return }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.live else { return }
                if let error = captured.fault { return self.fail(error, token) }
                self.consumeInput(token)
            }
        }
    }

    private func consumeInput(_ token: UInt64, woken: Bool = true) {
        for sample in captured.takeSamples(woken: woken) {
            guard token == generation else { return }
            sound(sample.level, sample.duration, sample.packet)
        }
    }

    private func observeInput(native: AVAudioFormat, token: UInt64) {
        // Route changes arrive on a private audio queue. Do not stop or
        // dismantle the graph from inside the notification handler.
        deviceObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.live, self.tapped else { return }
                if !self.engine.isRunning || self.engine.inputNode.outputFormat(forBus: 0) != native {
                    self.fail(Failure.inputChanged, token)
                }
            }
        }
        firstPacket = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.generation == token, self.live,
                  self.captured.seconds == 0 else { return }
            self.fail(Failure.unavailable, token)
        }
    }

    private func begin(_ pause: Double) -> UInt64 {
        finish(keep: false)
        let playing = boundary.playing
        boundary = SpeechBoundary()
        if playing { boundary.playback(true, at: 0) }
        captured = InputTimeline()
        captured.doze(dozing)
        interruptionSent = false
        clock = 0
        self.pause = min(2.2, max(0.32, pause))
        return generation
    }

    private func verify(_ token: UInt64) throws {
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
    }

    private func fail(_ error: Error, _ token: UInt64) {
        guard generation == token else { return }
        finish(keep: false)
        onFault?(error)
    }

    public func stop(keep: Bool) { finish(keep: keep && live) }

    /// Feed a known local recording through the live input path, including
    /// real-time pacing and the same speech boundary detector.
    public func play(_ url: URL, hints: [String], language: AppLanguage = .chinese, pause: Double = 0.55) async throws {
        let token = begin(pause)
        do {
            let file = try SpeechRecording(url: url)
            let format = try await prepare(hints: hints, language: language, token: token)
            try verify(token)
            let tap = try audioCallback(file.format, format, token)
            live = true
            let clock = ContinuousClock()
            var next = clock.now
            while let duration = try await file.send(to: tap) {
                try verify(token)
                next += .seconds(duration)
                try await clock.sleep(until: next)
            }
            try verify(token)
            onPlayed?()
            for _ in 0..<30 {
                try verify(token)
                guard let duration = try await file.send(to: tap, padding: true) else { break }
                next += .seconds(duration)
                try await clock.sleep(until: next)
            }
        } catch {
            if generation == token { finish(keep: false) }
            throw error
        }
    }

    public var onPlayed: (() -> Void)?

    func flush() async {
        if live { finish(keep: true) }
        await flushTask?.value
    }

    public func finish(keep: Bool) {
        live = false
        _ = captured.end()
        if keep { consumeInput(generation) }
        else { _ = captured.takeSamples() }
        firstPacket?.cancel()
        firstPacket = nil
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        if tapped { engine.inputNode.removeTap(onBus: 0); engine.stop(); tapped = false }
        onLevel?(0)
        stuck?.cancel()
        barrierTask?.cancel()
        barrierTask = nil
        closingTask?.cancel()
        closingTask = nil
        excerpt = SpeechExcerpt()
        feed?.finish()
        feed = nil
        let (a, r, token) = (analyzer, reader, generation)
        analyzer = nil
        reader = nil
        flushTask?.cancel()
        flushTask = nil
        if !keep || captured.fault != nil {
            generation &+= 1
            (settled, volatile, lastPartial, damaged) = ("", "", "", false)
            r?.cancel()
            if let a { Task { await a.cancelAndFinishNow() } }
            return
        }
        flushTask = Task { [weak self] in
            await withTaskCancellationHandler {
                try? await a?.finalizeAndFinishThroughEndOfInput()
                await r?.value
            } onCancel: {
                r?.cancel()
                if let a { Task { await a.cancelAndFinishNow() } }
            }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.commit()
            self.flushTask = nil
        }
    }

    private func prepare(hints: [String], language: AppLanguage, token: UInt64) async throws -> AVAudioFormat {
        let recognizer = try await SpeechAssets.local(language, selection: selection)
        let t = recognizer.module
        if case .standard(let primary) = recognizer { retryLocale = primary.selectedLocales.first } else { retryLocale = nil }
        try verify(token)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw Failure.noModel }
        let a = SpeechAnalyzer(modules: [t])
        let ctx = AnalysisContext()
        ctx.contextualStrings[.general] = Array(hints.prefix(100))
        try? await a.setContext(ctx)
        try verify(token)
        // Latency cannot grow without bound. A dropped syllable invalidates the
        // utterance (notably a missing “don't”) rather than inducing an action.
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(96))
        (analyzer, feed, settled, volatile, committed, heardUntil) = (a, cont, "", "", .zero, .zero)
        (clock, lastVoice, lastMeter, loudness, spoke, voiced, closing) = (0, 0, -1, Loudness(), false, false, false)
        faintSent = false
        reader = Task { [weak self] in
            do {
                switch recognizer {
                case .standard(let t):
                    for try await r in t.results {
                        guard let self, !Task.isCancelled, self.generation == token else { return }
                        self.receive(r.range, final: r.isFinal, text: r.text)
                    }
                case .compatible(let t):
                    for try await r in t.results {
                        guard let self, !Task.isCancelled, self.generation == token else { return }
                        self.receive(r.range, final: r.isFinal, text: r.text)
                    }
                }
            } catch {
                if !Task.isCancelled { self?.fail(error, token) }
            }
        }
        try await a.start(inputSequence: stream)
        try verify(token)
        return format
    }

    private func receive(_ range: CMTimeRange, final: Bool, text: @autoclosure () -> AttributedString) {
        let end = range.end
        // A result can overtake the wake-up on a busy main actor. Apply all
        // earlier meter ticks before deciding whether speech was present.
        if live, end.seconds > clock { consumeInput(generation, woken: false) }
        #if DEBUG
        inspectInput?("t=\(clock) got \(range.start.seconds)-\(end.seconds) final=\(final) committed=\(committed.seconds) voiced=\(voiced) text=\(String(text().characters))")
        #endif
        guard captured.fault == nil, end > committed + CMTime(value: 1, timescale: 20) else { return }
        heardUntil = max(end, heardUntil)
        switch boundary.lane(start: range.start.seconds, end: end.seconds) {
        case .ignore: return
        case .stopOnly:
            if live, !interruptionSent, VoiceInput.interrupt(String(text().characters)) {
                interruptionSent = true
                onInterrupt?()
            }
        case .command:
            let s = String(text().characters)
            // The recognizer is the better judge of a faint voice. It only needs
            // to agree with a rise above the room. Flat noise still counts as
            // silence, where single hallucinated words come from.
            if !voiced, loudness.rose, SpeechRecheck.substantial(s) { voiced = true }
            guard voiced else { return }
            if final {
                if !SpeechRecheck.hasWords(s), SpeechRecheck.hasWords(volatile) {
                    damaged = true
                    return
                }
                settled += s
                volatile = ""
            } else { volatile = s }
            heard()
        }
    }

    func updateHints(_ hints: [String]) async {
        guard let a = analyzer, live else { return }
        let ctx = AnalysisContext()
        ctx.contextualStrings[.general] = Array(hints.prefix(100))
        try? await a.setContext(ctx)
    }

    private var utterance: String {
        (settled + volatile).trimmingCharacters(in: CharacterSet(charactersIn: "，。！ ").union(.whitespacesAndNewlines))
    }

    private func heard() {
        let u = utterance
        guard !u.isEmpty, u != lastPartial else { return }
        lastPartial = u
        if live { onPartial?(u) }
        // 环境太吵、听不出停顿时的退路。
        stuck?.cancel()
        stuck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { self?.close() }
        }
    }

    /// 每一小段声音到达时调用。安静超过半秒，就让识别器立刻交出结果。
    private func sound(_ raw: Float, _ dur: Double, _ packet: AnalyzerInput) {
        clock += dur
        guard !boundary.playing, clock >= boundary.resume else { return }
        if live, clock - lastMeter >= 1 / 24.0 {
            lastMeter = clock
            onLevel?(loudness.meter(raw))
        }
        let active = loudness.hears(raw, for: dur)
        if live, !faintSent, !voiced, !active, lastPartial.isEmpty, clock - boundary.resume >= 6, !loudness.everRose {
            faintSent = true
            onFaint?()
        }
        if retryLocale != nil, clock - dur >= boundary.resume {
            excerpt.append(packet, duration: dur, speaking: active)
        }
        if active {
            (lastVoice, spoke, voiced) = (clock, true, true)
        } else if spoke, clock - lastVoice >= pause {
            close()
        }
    }

    /// 停顿即一句说完；麦克风继续开着，方便接着改口。
    private func close() {
        guard live, !closing, let a = analyzer else { return }
        (closing, spoke) = (true, false)
        let end = lastVoice, token = generation, through = clock
        let samples = excerpt
        excerpt = SpeechExcerpt()
        #if DEBUG
        inspectInput?("closing t=\(clock) voiceEnd=\(end) settled=\(settled) volatile=\(volatile)")
        #endif
        closingTask = Task { [weak self] in
            try? await a.finalize(through: CMTime(seconds: max(end, through - 0.15), preferredTimescale: 48000))
            guard let self, self.generation == token, !Task.isCancelled else { return }
            for _ in 0..<40 where !self.damaged && (self.heardUntil.seconds < end - 0.1 || !self.volatile.isEmpty) {
                guard !Task.isCancelled, self.generation == token else { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled, self.generation == token else { return }
            if self.damaged, let locale = self.retryLocale {
                let preview = self.utterance
                let fresh = await SpeechRecheck.recover(samples.packets, locale: locale, preview: preview)
                guard !Task.isCancelled, self.generation == token, self.live, self.captured.fault == nil else { return }
                #if DEBUG
                self.inspectInput?("recheck " + (fresh ?? "inconclusive"))
                #endif
                if let fresh, !self.spoke, self.utterance == preview {
                    (self.settled, self.volatile, self.damaged) = (fresh, "", false)
                }
            }
            self.closing = false
            self.commit()
        }
    }

    private func commit() {
        guard captured.fault == nil else { return }
        let u = utterance
        stuck?.cancel()
        lastPartial = ""
        #if DEBUG
        inspectInput?("commit t=\(clock) through=\(heardUntil.seconds) text=\(u)")
        #endif
        if damaged || !volatile.isEmpty { return fail(Failure.unclear, generation) }
        (committed, settled, volatile, voiced) = (heardUntil, "", "", spoke)
        loudness.settle()
        if SpeechRecheck.hasWords(u) { onFinal?(u) }
    }
}
