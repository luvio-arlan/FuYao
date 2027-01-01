import AVFoundation
import Speech
import XCTest
import os
@testable import FuYaoKit

@MainActor
final class AudioTapTests: XCTestCase {
    private static let rate = 48_000.0

    nonisolated private static func tone(_ format: AVAudioFormat, frames: AVAudioFrameCount = 4800) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            buffer.floatChannelData![0][i] = Float(sin(2 * .pi * 440 * Double(i) / format.sampleRate) * 0.25)
        }
        return buffer
    }

    // Cross executors with only the Sendable tap and a sample rate. The
    // background worker owns its format and every buffer passed into the tap.
    @concurrent nonisolated private static func feedFromWorker(_ callback: Dictation.Tap, rate: Double) async throws {
        XCTAssertFalse(Thread.isMainThread)
        let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let samples = try tone(native)
        for i in 0..<4 {
            callback(samples, AVAudioTime(sampleTime: Int64(i * 4800), atRate: rate))
        }
    }

    func testBackgroundAudioCallbackResamplesAndStopsAtFirstDroppedPacket() async throws {
        let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1))
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let captured = InputTimeline()
        let events = OSAllocatedUnfairLock(initialState: [Dictation.InputEvent]())
        let callback = try Dictation.makeTap(from: native, to: target, feed: feed, captured: captured) { event in
            events.withLock { $0.append(event) }
        }
        // In Swift 6 even a tiny tap that inherits MainActor will trap here.
        try await Self.feedFromWorker(callback, rate: Self.rate)
        feed.finish()
        let observed = events.withLock { $0 }
        XCTAssertEqual(observed.count, 2)
        guard case .samples(let level, let duration, _) = observed.first, case .fault(.overflow) = observed.last else {
            return XCTFail("A dropped packet must close the feed with one fault")
        }
        XCTAssertEqual(level, 0.177, accuracy: 0.002)
        // The resampler primes on its first buffer. Compare the clock to the
        // samples the recognizer actually received, not the input frame count.
        XCTAssertTrue((0.070...0.101).contains(duration))
        var count = 0
        for await input in stream {
            count += 1
            #if compiler(>=6.4)
            if #available(macOS 27, *) {
                XCTAssertEqual(input.bufferDuration.seconds, duration, accuracy: 1.0 / 16_000)
                continue
            }
            #endif
            XCTAssertEqual(Double(input.buffer.frameLength) / 16_000, duration)
        }
        XCTAssertEqual(count, 1)
    }

    func testSampleClockUsesThePreviousPacketSizeAndResetsOnMissingTime() {
        let timeline = InputTimeline()
        func accept(_ offset: Int64, frames: AVAudioFrameCount) -> Bool {
            timeline.continuous(at: AVAudioTime(sampleTime: offset, atRate: Self.rate), frames: frames, rate: Self.rate)
        }
        XCTAssertTrue(accept(120, frames: 480))
        XCTAssertTrue(accept(600, frames: 960))
        XCTAssertFalse(accept(1_800, frames: 480))
        XCTAssertTrue(timeline.continuous(at: AVAudioTime(hostTime: 1), frames: 240, rate: Self.rate))
        XCTAssertTrue(accept(8_000, frames: 240))
        XCTAssertFalse(accept(8_000, frames: 240))
    }

    func testAStalledInterfaceAlsoStopsEvenIfTheAnalyzerNeverDropsAPacket() throws {
        let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1))
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        for frames: AVAudioFrameCount in [240, 4_800] {
            // Hold the interface queue. Nothing here goes to a microphone.
            let (unbounded, feed) = AsyncStream<AnalyzerInput>.makeStream()
            defer { withExtendedLifetime(unbounded) { feed.finish() } }
            let captured = InputTimeline()
            let errors = OSAllocatedUnfairLock(initialState: [Dictation.Failure]())
            let tap = try Dictation.makeTap(from: native, to: target, feed: feed, captured: captured) { event in
                if case let .fault(reason) = event { errors.withLock { $0.append(reason) } }
            }
            let pcm = try Self.tone(native, frames: frames)
            for i in 0..<200 {
                tap(pcm, AVAudioTime(sampleTime: Int64(i) * Int64(frames), atRate: native.sampleRate))
            }
            XCTAssertEqual(errors.withLock { $0 }, [.overflow])
            XCTAssertFalse(captured.active)
            XCTAssertEqual(captured.fault, .overflow)
            XCTAssertLessThanOrEqual(captured.seconds, min(1.6, 96 * Double(frames) / Self.rate))
            XCTAssertFalse(captured.end())
            XCTAssertTrue(captured.takeSamples().isEmpty, "No partial audio may escape after overflow.")
        }
    }

    func testOneWakeupPerBatchAndMeterCannotReorderTheAnalyzerPackets() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        buffer.int16ChannelData![0].initialize(repeating: 0, count: 160)
        let packet = AnalyzerInput(buffer: buffer)
        let captured = InputTimeline()
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
        defer { withExtendedLifetime(stream) { feed.finish() } }
        XCTAssertFalse(captured.requestDrain())
        for group in 0..<10 {
            for i in 0..<90 {
                let level = Float(group * 90 + i) / 1000
                XCTAssertEqual(captured.deliver(packet, level: level, duration: 0.01, to: feed), .accepted)
                XCTAssertEqual(captured.requestDrain(), i == 0)
                // A transcription result can consume an earlier batch before
                // the scheduled meter wake-up runs. It must not post another.
                if i == 44 {
                    XCTAssertEqual(captured.takeSamples(woken: false).map(\.level), (0..<45).map { Float(group * 90 + $0) / 1000 })
                }
            }
            XCTAssertEqual(captured.takeSamples().map(\.level), (45..<90).map { Float(group * 90 + $0) / 1000 })
        }
        XCTAssertEqual(captured.seconds, 9.0, accuracy: 0.00001)
        XCTAssertFalse(captured.requestDrain())
        XCTAssertTrue(captured.end())
        XCTAssertEqual(captured.deliver(packet, level: 0, duration: 0.01, to: feed), .closed)
        XCTAssertTrue(captured.takeSamples().isEmpty)
    }

    func testUnsupportedAnalyzerFormatIsRejectedBeforeTheNonthrowingSpeechInitializer() throws {
        let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1))
        let (_, feed) = AsyncStream<AnalyzerInput>.makeStream()
        defer { feed.finish() }
        XCTAssertThrowsError(try Dictation.makeTap(from: native, to: native, feed: feed, captured: InputTimeline(), report: { _ in }))
    }

    func testMissingIntervalOrDeviceChangeStopsBeforeAnyFurtherPackets() async throws {
        let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1))
        let other = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        for deviceChange in [false, true] {
            let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
            let timeline = InputTimeline()
            let events = OSAllocatedUnfairLock(initialState: [Dictation.InputEvent]())
            let callback = try Dictation.makeTap(from: native, to: target, feed: feed, captured: timeline) { event in
                events.withLock { $0.append(event) }
            }
            let good = try Self.tone(native)
            callback(good, AVAudioTime(sampleTime: 0, atRate: native.sampleRate))
            let seconds = timeline.seconds
            let discontinuity = AVAudioTime(sampleTime: 9600, atRate: native.sampleRate)
            callback(try Self.tone(deviceChange ? other : native), discontinuity)
            callback(good, discontinuity)
            feed.finish()
            XCTAssertEqual(timeline.seconds, seconds)
            XCTAssertFalse(timeline.active)
            XCTAssertFalse(timeline.end(), "Stopping cannot clear a captured fault")
            XCTAssertEqual(timeline.fault, deviceChange ? .inputChanged : .signalLost)
            XCTAssertEqual(events.withLock { $0.count }, 2)
            var packets = 0
            for await _ in stream { packets += 1 }
            XCTAssertEqual(packets, 1)
        }
    }

    func testClosedMicrophoneIgnoresLateSamplesAndCannotTouchTheNewClock() throws {
        let previous = InputTimeline(), fresh = InputTimeline()
        let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1))
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let (_, feed) = AsyncStream<AnalyzerInput>.makeStream()
        defer { feed.finish() }
        let old = try Dictation.makeTap(from: native, to: target, feed: feed, captured: previous,
                                        report: { _ in XCTFail("Discard input from a retired tap") })
        XCTAssertTrue(previous.end())
        let samples = try Self.tone(native)
        old(samples, AVAudioTime(sampleTime: 0, atRate: native.sampleRate))
        XCTAssertEqual(previous.seconds, 0)
        XCTAssertEqual(fresh.seconds, 0)
        XCTAssertNil(previous.fault)
        XCTAssertTrue(fresh.active)
    }

    private func scheduleTone(on player: AVAudioPlayerNode, format: AVAudioFormat) throws {
        // A synchronous enqueue is intentional. Completion requires manual rendering below.
        player.scheduleBuffer(try Self.tone(format, frames: 48_000))
    }

    func testAudioEngineDeliversProductionTapOffMainThreadWithoutMicrophone() async throws {
        // Render only to memory. No mic access or system sound output.
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let source = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1))
        let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(32))
        let captured = InputTimeline()
        let peak = OSAllocatedUnfairLock(initialState: Float.zero)
        let tap = try Dictation.makeTap(from: source, to: target, feed: feed, captured: captured) { event in
            if case .samples(let level, _, _) = event, !Thread.isMainThread {
                peak.withLock { $0 = max($0, level) }
            }
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: source)
        try engine.enableManualRenderingMode(.offline, format: source, maximumFrameCount: 1024)
        try Dictation.install(tap, on: player, format: source)
        defer {
            player.removeTap(onBus: 0)
            engine.stop()
            engine.disableManualRenderingMode()
            feed.finish()
        }
        try engine.start()
        try scheduleTone(on: player, format: source)
        player.play()
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 1024))
        for _ in 0..<48 {
            _ = try engine.renderOffline(1024, to: buffer)
            try await Task.sleep(for: .milliseconds(1))
        }
        for _ in 0..<100 where captured.seconds < 0.5 {
            try await Task.sleep(for: .milliseconds(5))
        }
        feed.finish()
        var frames = 0
        for await _ in stream { frames += 1 }
        XCTAssertGreaterThan(frames, 0)
        XCTAssertEqual(peak.withLock { $0 }, 0.177, accuracy: 0.008)
        XCTAssertGreaterThan(captured.seconds, 0.4)
    }
}
