#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import Synchronization

/// Deliberately no raw prompts, endpoints, provider responses, model names,
/// document titles, window labels or paths. Adding an event doesn't grant its
/// payload a path to disk. Keep the names compatible with the bench v1 schema.
struct LedgerRecord: Sendable {
    let name, task, scenario, kind: String
    let time: Double
    let seq: Int
    let data: [String: any Sendable]

    struct Trace: Sendable {
        let session: String
        let revision: UInt64
    }
    var trace: Trace?
    private static let traceNumbers: Set<String> = ["corr_id", "request_id", "input_ms", "claim_ms", "submit_ms", "ordinal", "pair", "frozen_ms", "physical",
        "saves", "title_matches", "title_empty", "other_unchanged"]
    private static let numeric: Set<String> = [
        "checked", "writes", "count", "changed", "total", "elements", "ms", "latency_ms",
        "ready_ms", "bytes", "chars", "obs_seq", "input", "cached", "output", "code",
        "yes", "spoken", "stable", "cancelled", "started", "finder", "local", "partial", "always"
    ]
    private static let symbols: Set<String> = [
        "action_id", "outcome", "provider", "verb", "role", "way", "reason", "status",
        "evidence", "source", "part", "policy", "scope_hash", "bytes_class"
    ]

    private static func symbol(_ s: String) -> Bool {
        s.utf8.count <= 80 && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
            $0 == 95 || $0 == 45 || $0 == 46 || $0 == 63
        }
    }

    func encode() -> Data? {
        guard Self.symbol(name), Self.symbol(task), Self.symbol(scenario), Self.symbol(kind) else { return nil }
        var fields: [String: Any] = [:]
        for (key, value) in data {
            if Self.numeric.contains(key) || (trace != nil && Self.traceNumbers.contains(key)),
               let n = value as? NSNumber, n.doubleValue.isFinite {
                fields[key] = n
            } else if Self.symbols.contains(key), let text = value as? String, Self.symbol(text) {
                fields[key] = text
            } else if ["verified", "needs_review", "failed_or_unexecuted"].contains(key),
                      let ids = value as? [String], ids.count <= 8192, ids.allSatisfy(Self.symbol) {
                fields[key] = ids
            }
        }
        var obj: [String: Any] = ["v": 1, "task_id": task, "scenario": scenario, "class": kind,
                                  "name": name, "ts_ms": time, "seq": seq, "data": fields]
        if let trace {
            obj["v"] = 2
            obj["session_id"] = trace.session
            obj["instr_rev"] = trace.revision
        }
        return try? JSONSerialization.data(withJSONObject: obj)
    }
}

/// One serial consumer batches short bursts. No lock is held during encoding
/// or filesystem work. Best-effort diagnostics cannot delay a desktop action.
final class LedgerStorage: Sendable {
    private let file: URL
    private let limit: Int
    let previous: URL
    private let legacy: URL?
    private let queue = DispatchQueue(label: "app.fuyao.activity", qos: .utility)
    private let pending = Mutex<[LedgerRecord]>([])

    init(file: URL, limit: Int, legacy: URL?) {
        self.file = file
        self.limit = limit
        self.legacy = legacy
        previous = file.deletingPathExtension().appendingPathExtension("previous.jsonl")
    }

    func enqueue(_ record: LedgerRecord) {
        let start = pending.withLock { items -> Bool in
            guard items.count < 32_768 else { return false }
            items.append(record)
            return items.count == 1
        }
        if start { queue.asyncAfter(deadline: .now() + .milliseconds(32)) { self.drain() } }
    }

    func flush() { queue.sync { drain() } }

    private var candidates: [URL] { [file, previous, legacy].compactMap { $0 } }

    func files() -> [URL] {
        queue.sync {
            drain()
            return candidates.filter { isOwned($0, orAbsent: false) }
        }
    }

    func clear() -> Bool {
        queue.sync {
            pending.withLock { $0.removeAll() }
            guard candidates.allSatisfy({ isOwned($0, orAbsent: true) }) else { return false }
            return candidates.allSatisfy { unlink($0.path) == 0 || errno == ENOENT }
        }
    }

    private func regular(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() && info.st_nlink == 1
    }

    private func isOwned(_ item: URL, orAbsent: Bool) -> Bool {
        var info = stat()
        guard lstat(item.path, &info) == 0 else { return orAbsent && errno == ENOENT }
        return regular(info)
    }

    private func drain() {
        let records = pending.withLock { items in
            let result = items
            items = []
            return result
        }
        guard !records.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var batch = Data()
            for record in records {
                guard let encoded = record.encode(), encoded.count < limit else { continue }
                if batch.count + encoded.count + 1 > min(limit, 64 * 1_024), !batch.isEmpty {
                    try append(batch)
                    batch.removeAll(keepingCapacity: true)
                }
                batch.append(encoded)
                batch.append(10)
            }
            if !batch.isEmpty { try append(batch) }
        } catch {
            // Optional diagnostics must not feed an error back into this log.
        }
    }

    private func append(_ bytes: Data) throws {
        let flags = O_APPEND | O_WRONLY | O_CREAT | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW
        // One retry after moving a full file. Re-open per batch so an
        // externally removed diagnostic file never stays open indefinitely.
        for attempt in 0...1 {
            let fd = open(file.path, flags, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, regular(info), fchmod(fd, 0o600) == 0 else {
                throw CocoaError(.fileWriteNoPermission)
            }
            if info.st_size <= limit - bytes.count {
                try handle.write(contentsOf: bytes)
                return
            }
            var current = stat()
            guard attempt == 0, lstat(file.path, &current) == 0,
                  current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                  isOwned(previous, orAbsent: true), rename(file.path, previous.path) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }
}
