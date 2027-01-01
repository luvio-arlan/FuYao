import AVFoundation

/// One replaceable readout. Generation and playback share a cancellation
/// boundary, but the microphone is gated only while sound is actually playing.
@MainActor
final class Voice: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    var onChange: (Bool) -> Void = { _ in }
    var onFallback: (Bool) -> Void = { _ in }
    var onShare: @MainActor @Sendable (Int) throws -> Void = { _ in throw CancellationError() }
    var muted = false
    private var mouth: AVSpeechSynthesizer?
    private var current: AVSpeechUtterance?
    private var completion: (() -> Void)?
    #if DEBUG
    var testReader: ((String, @escaping @MainActor () -> Void) -> Void)?
    #endif
    private var player: AVAudioPlayer?
    private var generation: UInt64 = 0
    private var render: Task<Void, Never>?
    private var speaking = false
    private var best: [String:AVSpeechSynthesisVoice] = [:]

    func say(_ text: String, requested: Bool = false, replyFrom: ModelProfile? = nil) {
        guard !muted, requested || Prefs.shared.speaks else { return }
        guard let line = requested ? String(text.prefix(2400)) : Self.line(text), !line.isEmpty else { return }
        hush()
        let policy = Prefs.shared.speech
        let path = policy.route(replyFrom: replyFrom, requested: requested)
        if path == .system { system(line); return }
        let ticket = generation
        render = Task { [weak self] in
            do {
                let data: Data
                if path == .local {
                    data = try await policy.renderLocal(line)
                } else {
                    try Task.checkCancellation()
                    guard let key = Vault.read("openai"), !key.isEmpty else { throw URLError(.userAuthenticationRequired) }
                    guard let self, self.generation == ticket else { return }
                    data = try await RealtimeVoice.audio(line, key: key, beforeDispatch: self.onShare)
                }
                guard let self, !Task.isCancelled, ticket == self.generation else { return }
                let p = try AVAudioPlayer(data: data)
                guard p.duration > 0, p.duration <= 60, p.numberOfChannels <= 2 else { throw URLError(.cannotDecodeRawData) }
                p.delegate = self
                p.prepareToPlay()
                self.player = p
                self.change(true)
                guard p.play() else { throw URLError(.cannotDecodeRawData) }
                self.onFallback(false)
            } catch {
                guard let self, !Task.isCancelled, ticket == self.generation else { return }
                self.player = nil
                self.onFallback(true)
                self.system(line)
            }
        }
    }

    /// Explicit reading always stays on the Mac. Only natural completion
    /// advances the cursor. Stopping or replacing speech leaves it in place.
    func read(_ line: String, then done: @escaping () -> Void) {
        #if DEBUG
        if let testReader {
            let ticket = generation
            testReader(line) { [weak self] in
                guard self?.generation == ticket else { return }
                done()
            }
            return
        }
        #endif
        guard !muted else { return }
        completion = done
        system(line)
    }

    private func system(_ line: String) {
        let m = mouth ?? AVSpeechSynthesizer()
        m.delegate = self
        mouth = m
        let u = AVSpeechUtterance(string: line)
        let lang = line.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } ? "zh-CN" : "en-US"
        if best[lang] == nil {
            best[lang] = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang }.max { $0.quality.rawValue < $1.quality.rawValue }
        }
        u.voice = best[lang] ?? AVSpeechSynthesisVoice(language: lang)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(max(0.7, min(1.5, Prefs.shared.speech.speed)))
        current = u
        change(true)
        m.speak(u)
    }

    private func change(_ on: Bool) {
        if speaking != on { speaking = on; onChange(on) }
    }

    func hush() {
        generation &+= 1
        render?.cancel()
        render = nil
        current = nil
        completion = nil
        player?.stop()
        player = nil
        mouth?.stopSpeaking(at: .immediate)
        change(false)
    }

    nonisolated static func line(_ text: String) -> String? {
        let t = text.filter { !"*#`_>".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.count > 120 ? nil : t
    }

    /// Keep voice guidance useful even for long answers. The rest stays
    /// available for reading and can be requested with a follow-up.
    nonisolated static func firstSentence(_ text: String) -> String? {
        if let line = line(text) { return line }
        guard let end = text.firstIndex(where: { "。！\n!?".contains($0) || $0 == "." }) else { return nil }
        return line(String(text[...end]))
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finished(utterance, success: true) }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { finished(utterance, success: false) }
    nonisolated private func finished(_ utterance: AVSpeechUtterance, success: Bool) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current = self.current, ObjectIdentifier(current) == id else { return }
            let done = self.completion
            self.completion = nil
            self.current = nil
            if success { done?() }
            if self.current == nil { self.change(false) }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) {
        finishedAudio(ObjectIdentifier(player))
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error _: Error?) {
        finishedAudio(ObjectIdentifier(player))
    }
    nonisolated private func finishedAudio(_ id: ObjectIdentifier) {
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            self.change(false)
        }
    }
}
