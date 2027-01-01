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

    // v2 is another projection of the same events. Only user input advances
    // its revision. A cancellation tombstone isn't another user request.
    private let session = UUID().uuidString
    private let traceStorage: LedgerStorage?
    private var revision: UInt64?
    private var traceSeq = 0, requestSeq = 0
    private var actions: [String: (revision: UInt64, correlation: UInt64?)] = [:]

    struct Request {
        fileprivate let task: String
        fileprivate let revision: UInt64?
        fileprivate let id: Int
    }

    public convenience init(url: URL?, recording: Bool = true, legacy: URL? = nil) {
        self.init(url: url, recording: recording, maxBytes: 4 * 1_024 * 1_024, legacy: legacy)
    }

    init(url: URL?, recording: Bool = true, maxBytes: Int, legacy: URL? = nil) {
        self.url = url
        self.recording = recording
        storage = url.map { LedgerStorage(file: $0, limit: maxBytes, legacy: legacy) }
        traceStorage = url.map {
            LedgerStorage(file: $0.deletingPathExtension().appendingPathExtension("v2.jsonl"),
                          limit: maxBytes, legacy: nil)
        }
    }

    nonisolated public static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    public func begin(_ id: String) {
        taskId = id
        seq = 0
        events.removeAll(keepingCapacity: true)
        revision = nil
        traceSeq = 0
        requestSeq = 0
        actions.removeAll()
    }

    func endTask() {
        revision = nil
        actions.removeAll()
    }

    func beginRevision(_ id: UInt64, submittedAt: Double) {
        revision = id
        trace("input_submitted", ["input_ms": submittedAt])
    }

    func queueRequest() -> Request {
        requestSeq += 1
        let request = Request(task: taskId, revision: revision, id: requestSeq)
        trace("model_queued", request: request)
        return request
    }

    func dispatched(_ id: String, correlation: UInt64) {
        actions[id]?.correlation = correlation
        log("action_dispatched", ["action_id": id])
    }

    #if DEBUG || FUYAO_DEV
    func draftOracle(saved: Bool, sends: Int, saves: Int, titleMatches: Bool, titleEmpty: Bool, otherUnchanged: Bool) {
        trace("draft_oracle", ["outcome": saved ? "saved" : "missing", "writes": sends, "saves":saves,
                               "title_matches":titleMatches, "title_empty":titleEmpty, "other_unchanged":otherUnchanged])
    }
    #endif

    public func answerView(_ outcome: CompletionOutcome) {
        trace("answer_view", ["outcome": outcome.rawValue])
    }

    func withDeliveryTrace<T: Sendable>(_ id: String, operation: @MainActor () async throws -> T) async rethrows -> T {
        let owner = taskId
        return try await DeliveryTrace.$onPost.withValue({ [weak self] mark, at in
            guard let self, self.taskId == owner else { return }
            var fields: [String:any Sendable] = ["action_id":id, "way":mark.way.rawValue, "ordinal":mark.number,
                                                  "claim_ms":mark.claimTime, "submit_ms":at]
            switch mark.phase {
            case .single: fields["part"] = "single"
            case .down: fields["part"] = "down"
            case .more(let pair): fields["part"] = "more"; fields["pair"] = pair
            case .up(let pair): fields["part"] = "up"; fields["pair"] = pair
            }
            if case .up = mark.phase { self.trace("platform_release",fields) }
            else { self.trace("platform_submit",fields) }
        }, operation: operation)
    }

    public func log(_ name: String, _ data: [String: any Sendable] = [:]) {
        log(name, data, request: nil)
    }

    func log(_ name: String, _ data: [String: any Sendable] = [:], request: Request?) {
        if let request, request.task != taskId { return }
        seq += 1
        let t = Self.now
        events.append((name, t))
        if events.count > 2000 { events.removeFirst(1000) }
        if recording {
            storage?.enqueue(.init(name: name, task: taskId, scenario: scenario, kind: klass,
                                   time: t, seq: seq, data: data))
        }
        // Legacy readback markers are adjacent and do not time the work.
        if name != "transcript_final" && name != "perception_event" && name != "context_ingested" {
            trace(name, data, request: request, at: t)
        }
    }

    func trace(_ name: String, _ data: [String: any Sendable] = [:], request: Request? = nil, at: Double = Ledger.now) {
        guard var rev = revision, !taskId.isEmpty else { return }
        var fields = data
        if let request {
            guard request.task == taskId, let owner = request.revision else { return }
            rev = owner
            fields["request_id"] = request.id
        }
        if let id = data["action_id"] as? String {
            if name == "intent_emitted" { actions[id] = (rev, nil) }
            guard let action = actions[id] else { return }
            rev = action.revision
            if let corr = action.correlation { fields["corr_id"] = corr }
        }
        traceSeq += 1
        guard recording, let traceStorage else { return }
        traceStorage.enqueue(.init(name: name, task: taskId, scenario: scenario, kind: klass,
                                   time: at, seq: traceSeq, data: fields, trace: .init(session: session, revision: rev)))
    }

    /// Used for an explicit reveal, the end of a benchmark or process exit.
    public func flush() {
        storage?.flush()
        traceStorage?.flush()
    }

    public func recordedFiles() -> [URL] { (storage?.files() ?? []) + (traceStorage?.files() ?? []) }

    /// Diagnostic files only. Never discard pending recovery state.
    @discardableResult
    public func clearFiles() -> Bool {
        let v1 = storage?.clear() ?? true
        let v2 = traceStorage?.clear() ?? true
        return v1 && v2
    }
}

/// Capture the actual API call boundary on the executing task. Concurrent
/// callbacks and a later dispatch must not inherit another action ID.
enum DeliveryTrace {
    @TaskLocal static var onPost: (@MainActor @Sendable (DeliveryGate.Mark, Double) -> Void)?

    // Log after the platform call. A slow callback cannot widen the interval
    // from the local claim to the beginning of the call.
    @MainActor static func record(_ mark: DeliveryGate.Mark, _ at: Double) {
        onPost?(mark, at)
    }
}
