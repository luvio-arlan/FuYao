import AVFoundation
import os
import Speech

/// State shared between exactly one audio tap and its speech reader. A
/// cancelled tap, including a late hardware callback, cannot affect a new turn.
struct InputTimeline: Sendable {
    struct Sample: Sendable {
        let level: Float
        let duration: Double
        let packet: AnalyzerInput
    }

    private struct State {
        var pending: [Sample] = []
        var pendingSeconds = 0.0
        var posted = false
        var seconds = 0.0
        var expectedSample: Double?
        var fault: Dictation.Failure?
        var closed = false
        /// 待命时安静超过这么久，就先把声音存在手边，不送去识别。
        var dozing = false
        var quiet = 0.0
        var ear = Loudness()
        var held: [Sample] = []
    }
    static let drowsy = 2.5, lead = 0.6
    private let state = OSAllocatedUnfairLock(initialState: State())

    var seconds: Double { state.withLock { $0.seconds } }
    var fault: Dictation.Failure? { state.withLock { $0.fault } }
    var active: Bool { state.withLock { !$0.closed } }
    // AVAudioEngine timestamps identify gaps that do not appear as
    // dropped AsyncStream elements. Never join two fragments into a command.
    func continuous(at time: AVAudioTime, frames: AVAudioFrameCount, rate: Double) -> Bool {
        state.withLock { clock in
            guard time.isSampleTimeValid, time.sampleRate == rate else {
                clock.expectedSample = nil
                return true
            }
            let sample = Double(time.sampleTime)
            defer { clock.expectedSample = sample + Double(frames) }
            guard let expected = clock.expectedSample else { return true }
            return abs(sample - expected) <= max(1, rate * 0.002)
        }
    }

    func doze(_ on: Bool) { state.withLock { ($0.dozing, $0.quiet) = (on, 0) } }

    enum Result { case accepted, held, overflow, closed }

    /// Many audio callbacks can arrive before one UI update. Schedule a
    /// single wake-up. The work item itself never captures any PCM buffers.
    func requestDrain() -> Bool {
        state.withLock {
            guard !$0.posted, $0.fault != nil || !$0.pending.isEmpty else { return false }
            $0.posted = true
            return true
        }
    }

    func takeSamples(woken: Bool = true) -> [Sample] {
        state.withLock {
            if woken { $0.posted = false }
            let batch = $0.pending
            $0.pending = []
            $0.pendingSeconds = 0
            return $0.fault == nil ? batch : []
        }
    }

    func deliver(_ packet: AnalyzerInput, level: Float, duration: Double, to feed: AsyncStream<AnalyzerInput>.Continuation) -> Result {
        // Publish audio and advance its clock in one critical section. Closing
        // the stream can never race an overflow into a valid final utterance.
        state.withLock {
            guard !$0.closed else { return .closed }
            // SpeechAnalyzer and the UI independently consume the same PCM.
            // Reject the entire utterance if either consumer falls behind.
            guard $0.pending.count < 96, $0.pendingSeconds + duration <= 1.6 else {
                $0.closed = true
                $0.fault = .overflow
                return .overflow
            }
            let sample = Sample(level: level, duration: duration, packet: packet)
            if $0.dozing {
                $0.quiet = $0.ear.hears(level, for: duration) ? 0 : $0.quiet + duration
                if $0.quiet > Self.drowsy {
                    $0.held.append(sample)
                    var kept = $0.held.reduce(0) { $0 + $1.duration }
                    while kept > Self.lead, let first = $0.held.first { kept -= first.duration; $0.held.removeFirst() }
                    return .held
                }
            }
            // The recognizer counts only the audio it is given, so the
            // clock here must skip whatever was let go while dozing.
            let batch = $0.held + [sample]
            $0.held = []
            for s in batch {
                switch feed.yield(s.packet) {
                case .enqueued:
                    $0.pending.append(s)
                    $0.pendingSeconds += s.duration
                    $0.seconds += s.duration
                case .terminated:
                    $0.closed = true
                    return .closed
                default:
                    $0.closed = true
                    $0.fault = .overflow
                    return .overflow
                }
            }
            return .accepted
        }
    }

    func end(_ fault: Dictation.Failure? = nil) -> Bool {
        state.withLock {
            guard !$0.closed else { return false }
            $0.closed = true
            $0.fault = fault
            return true
        }
    }
}

extension Dictation {
    enum InputEvent: Sendable {
        case samples(level: Float, duration: Double, packet: AnalyzerInput)
        case fault(Failure)
    }

    typealias Tap = @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void

    /// The newer throwing API reports setup failure without leaving a phantom
    /// tap. The Swift 6.2 / macOS 26 path has the same explicit isolation.
    nonisolated static func install(_ tap: @escaping Tap, on node: AVAudioNode, format: AVAudioFormat) throws {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                tap(AVAudioPCMBuffer(copying: buffer), time)
            }
            return
        }
        #endif
        node.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
    }

    // AVAudioNode delivers audio on its service queue. A closure created
    // inside start() can inherit MainActor even if it only schedules UI work.
    // Each tap owns a single converter. No borrowed PCM escapes this callback.
    nonisolated static func makeTap(
        from native: AVAudioFormat, to format: AVAudioFormat,
        feed: AsyncStream<AnalyzerInput>.Continuation,
        captured: InputTimeline,
        report: @escaping @Sendable (InputEvent) -> Void
    ) throws -> Tap {
        // AnalyzerInput(buffer:) is nonthrowing and may trap on float input.
        // This adapter is for Apple's mono Int16 SpeechTranscriber stream.
        guard native.sampleRate.isFinite, native.sampleRate > 0, native.channelCount > 0,
              format.commonFormat == .pcmFormatInt16, format.channelCount == 1,
              format.sampleRate.isFinite, format.sampleRate > 0,
              let converter = AVAudioConverter(from: native, to: format) else { throw Failure.unavailable }

        @Sendable func fail(_ error: Failure) {
            guard captured.end(error) else { return }
            feed.finish()
            report(.fault(error))
        }

        return { buffer, time in
            guard captured.active, buffer.frameLength != 0 else { return }
            guard buffer.format == native else { return fail(.inputChanged) }
            guard captured.continuous(at: time, frames: buffer.frameLength, rate: native.sampleRate) else {
                return fail(.signalLost)
            }
            let output: AVAudioPCMBuffer
            do {
                guard let converted = try convert(buffer, converter, format) else { return }
                output = converted
            } catch {
                return fail(.unavailable)
            }
            let duration = Double(output.frameLength) / format.sampleRate
            let level = rms(output)
            let packet = AnalyzerInput(buffer: output)
            switch captured.deliver(packet, level: level, duration: duration, to: feed) {
            case .accepted: report(.samples(level: level, duration: duration, packet: packet))
            case .overflow:
                feed.finish()
                report(.fault(.overflow))
            case .held, .closed: return
            }
        }
    }

    nonisolated private static func convert(_ buf: AVAudioPCMBuffer, _ conv: AVAudioConverter,
                                            _ format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        let frames = Double(buf.frameLength) * format.sampleRate / buf.format.sampleRate
        guard frames.isFinite, frames > 0, frames < Double(UInt32.max) - 16,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames) + 16)
        else { throw Failure.unavailable }
        // The converter may request input several times for one output buffer.
        let pending = OSAllocatedUnfairLock(initialState: true)
        var error: NSError?
        let result = conv.convert(to: out, error: &error) { _, status in
            let first = pending.withLock { available in
                defer { available = false }
                return available
            }
            status.pointee = first ? .haveData : .noDataNow
            return first ? buf : nil
        }
        guard result != .error, error == nil else { throw Failure.unavailable }
        // A resampler can consume a small priming buffer without producing output.
        return out.frameLength == 0 ? nil : out
    }

    // Measure the mono signal that actually reaches recognition. This also
    // handles multi-channel sources whose first input channel is silent.
    nonisolated private static func rms(_ buf: AVAudioPCMBuffer) -> Float {
        guard let p = buf.int16ChannelData?[0], buf.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buf.frameLength) {
            let sample = Float(p[i])
            sum += sample * sample
        }
        return sqrt(sum / Float(buf.frameLength)) / 32768
    }
}

/// A known local recording can exercise the production tap on a non-UI
/// executor without subscribing to a mic or playing anything through speakers.
actor SpeechRecording {
    private let file: AVAudioFile
    nonisolated let format: AVAudioFormat
    private let chunk: AVAudioFrameCount
    private var cursor: AVAudioFramePosition = 0

    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.sampleRate >= 20, format.sampleRate < 1_000_000 else { throw Dictation.Failure.unavailable }
        self.file = file
        self.format = format
        self.chunk = AVAudioFrameCount(format.sampleRate / 20)
    }

    func send(to tap: Dictation.Tap, padding: Bool = false) throws -> Double? {
        try Task.checkCancellation()
        guard padding || file.framePosition < file.length else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw Dictation.Failure.unavailable }
        if padding {
            buffer.frameLength = chunk
            for b in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                if let data = b.mData { memset(data, 0, Int(b.mDataByteSize)) }
            }
        } else {
            try file.read(into: buffer, frameCount: chunk)
        }
        guard buffer.frameLength > 0 else { return nil }
        tap(buffer, AVAudioTime(sampleTime: cursor, atRate: format.sampleRate))
        cursor += AVAudioFramePosition(buffer.frameLength)
        return Double(buffer.frameLength) / format.sampleRate
    }
}
