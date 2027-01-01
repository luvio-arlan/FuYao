/// A boundary in the *input audio timeline*, independent of when the
/// transcriber delivers a result. A single analyzer stays warm for both
/// dictation and interruption. Only the command lane is allowed to produce
/// text, make a choice, or reach the task router.
struct SpeechBoundary {
    enum Lane { case command, stopOnly, ignore }

    private(set) var playing = false
    private(set) var resume = 0.0
    private var began: Double?
    private var tail = 0.0

    mutating func newQuestion(at time: Double) {
        // Drop everything already captured, including a partial word crossing
        // into the new prompt. Finalizing this boundary starts a new utterance.
        resume = max(resume, time)
    }

    mutating func playback(_ active: Bool, at time: Double) {
        guard active != playing else { return }
        playing = active
        if active {
            began = time
            resume = max(resume, time)
        } else {
            // Allow the last rendered buffer and acoustic tail to clear.
            tail = time + 0.24
            resume = max(resume, tail)
        }
    }

    func lane(start: Double, end: Double) -> Lane {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return .ignore }
        if let began, end > began, playing || start < tail { return .stopOnly }
        return !playing && start >= resume ? .command : .ignore
    }
}
