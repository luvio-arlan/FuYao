import Foundation

/// Timing and outcomes only. The in-memory stream is synchronous, including
/// when recording is off. The core's crash recovery marker is independent.
@MainActor
public final class Ledger {
    public private(set) var events: [(name: String, at: Double)] = []
    public var scenario = "live", klass = "simple"
    public private(set) var taskId = ""
    public var recording: Bool
    private var seq = 0
    private let storage: LedgerStorage?
    public let url: URL?
    var previous: URL? { storage?.previous }

    public convenience init(url: URL?, recording: Bool = true, legacy: URL? = nil) {
        self.init(url: url, recording: recording, maxBytes: 4 * 1_024 * 1_024, legacy: legacy)
    }

    init(url: URL?, recording: Bool = true, maxBytes: Int, legacy: URL? = nil) {
        self.url = url
        self.recording = recording
        storage = url.map { LedgerStorage(file: $0, limit: maxBytes, legacy: legacy) }
    }

    nonisolated public static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    public func begin(_ id: String) {
        taskId = id
        seq = 0
        events.removeAll(keepingCapacity: true)
    }

    public func log(_ name: String, _ data: [String: any Sendable] = [:]) {
        seq += 1
        let t = Self.now
        events.append((name, t))
        if events.count > 2000 { events.removeFirst(1000) }
        guard recording, let storage else { return }
        storage.enqueue(.init(name: name, task: taskId, scenario: scenario, kind: klass,
                              time: t, seq: seq, data: data))
    }

    /// Used for an explicit reveal, the end of a benchmark or process exit.
    public func flush() { storage?.flush() }

    public func recordedFiles() -> [URL] { storage?.files() ?? [] }

    /// Diagnostic files only. Never discard pending recovery state.
    @discardableResult
    public func clearFiles() -> Bool { storage?.clear() ?? true }
}
