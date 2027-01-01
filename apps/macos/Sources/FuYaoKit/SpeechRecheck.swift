import Foundation
import Speech

/// Short, contiguous audio from one command only. No mic history is kept
/// across a question, playback, stop, fault, or a completed command. The
/// analyzer already owns the PCM bytes. These are references, not copies.
struct SpeechExcerpt: Sendable {
    private var samples: [(AnalyzerInput, Double)] = []
    private var duration = 0.0
    private var started = false
    private var oversized = false

    mutating func append(_ packet: AnalyzerInput, duration seconds: Double, speaking: Bool) {
        guard !oversized else { return }
        started = started || speaking
        samples.append((packet, seconds))
        duration += seconds
        if !started {
            // Keep the consonant before the first strong vowel.
            while samples.count > 1 && (duration > 0.32 || samples.count > 28) {
                duration -= samples.removeFirst().1
            }
        }
        if duration > 9 || samples.count > 512 {
            // Never re-run just the tail of a long instruction.
            samples = []
            oversized = true
        }
    }

    var packets: [AnalyzerInput] {
        started && !oversized ? samples.map(\.0) : []
    }
}

/// Some SpeechTranscriber sessions publish a valid volatile sentence
/// followed by a final consisting entirely of punctuation. Never submit a
/// guess from the preview. Only a new *final* from this same audio may
/// recover the sentence, and it must agree with the last preview.
enum SpeechRecheck {
    static func hasWords(_ line: String) -> Bool { line.contains { $0.isLetter || $0.isNumber } }

    /// Two Han characters or two words. Shorter output may be invented from silence.
    static func substantial(_ line: String) -> Bool {
        let han = line.unicodeScalars.lazy.filter { (0x3400...0x9FFF).contains($0.value) }.count
        return han >= 2 || line.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count >= 2
    }

    static func accepts(_ final: String, preview: String) -> Bool {
        func normalized(_ line: String) -> String {
            line.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: .init(charactersIn: ".!。！"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return hasWords(final) && normalized(final) == normalized(preview)
    }

    static func recover(_ packets: [AnalyzerInput], locale: Locale, preview: String) async -> String? {
        guard !packets.isEmpty, hasWords(preview), !Task.isCancelled else { return nil }
        let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [t])
        return await withTaskCancellationHandler {
            let timeout = Task {
                try? await Task.sleep(for: .milliseconds(850))
                if !Task.isCancelled { await analyzer.cancelAndFinishNow() }
            }
            defer { timeout.cancel() }
            do {
                let stream = AsyncStream<AnalyzerInput> { feed in
                    for packet in packets { feed.yield(packet) }
                    feed.finish()
                }
                _ = try await analyzer.analyzeSequence(stream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                var text = ""
                for try await result in t.results where result.isFinal {
                    text += String(result.text.characters)
                }
                return !Task.isCancelled && accepts(text, preview: preview) ? text : nil
            } catch {
                await analyzer.cancelAndFinishNow()
                return nil
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
