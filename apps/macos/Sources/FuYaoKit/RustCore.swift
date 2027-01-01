import CoreFFI
import Foundation

public enum RustCoreError: Error, LocalizedError, Sendable {
    case handleUnavailable
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .handleUnavailable: L("核心没有启动", "FuYao couldn’t start the task engine.")
        case .rejected(let msg): msg
        }
    }
}

/// 核心命令。只解码平台要用到的字段；策略全部留在核心。
public enum CoreCommand: Sendable {
    public struct Dispatch: Sendable {
        public let actionId: String
        public let verb: String
        public let target: Target
        public let params: [String: String]
        public let corrId: UInt64
        public let expectedEffect: String
    }

    public struct Gate: Sendable {
        public let actionId: String
        public let outcome: String
        public let reasonCode: String
        public let reason: String
        public let riskClass: String
    }

    public struct Confirm: Sendable, Equatable {
        public let actionId: String
        public let hash: String
        public let reason: String
    }

    /// 单个动作落定。状态只来自核心，界面不自行推断。
    public struct Settled: Codable, Sendable {
        public let actionId: String
        public let status: String
        public let reasonCode: String?
        public let undoable: Bool
        public let undoneBy: String?
    }

    case dispatch(Dispatch)
    case gate(Gate)
    case confirm(Confirm)
    case cancel
    case timer(id: UInt64, fireAt: Double)
    case report(TaskReport)
    case settled(Settled)
    case revision(UInt64)
    case other(String)
}

public struct Target: Codable, Sendable, Equatable {
    public var kind: String
    public var ref: String?
    public var label: String?
    public var role: String?
    public var appId: String?

    public init(kind: String, ref: String? = nil, label: String? = nil, role: String? = nil, appId: String? = nil) {
        (self.kind, self.ref, self.label, self.role, self.appId) = (kind, ref, label, role, appId)
    }
}

public struct TaskReport: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public let actionId: String
        public let reasonCode: String
        public let detail: String
    }

    /// Only the host can bind AX objects. Nil means no independent task
    /// assessment. The arrays below remain the core's per-action evidence.
    public internal(set) var goalVerified: Bool?
    public let verified: [String]
    public let needsReview: [Item]
    public let failedOrUnexecuted: [Item]
    public let irreversible: [String]
    public let undoable: [String]
}

/// 共享核心的 Swift 持有者。只在主线程使用；不重写任何策略。
public final class RustCore {
    private var handle: OpaquePointer?

    public init() { handle = fuya_core_create() }

    private init(handle: OpaquePointer) { self.handle = handle }

    deinit { if let handle { fuya_core_destroy(handle) } }

    /// 从崩溃前的快照恢复。已派发未核验的动作会被核心标为结果未知。
    public static func restore(_ snapshot: Data) -> RustCore? {
        snapshot.withUnsafeBytes { raw in
            fuya_core_restore(raw.bindMemory(to: CChar.self).baseAddress, snapshot.count)
        }.map(RustCore.init(handle:))
    }

    /// ABI 与协议版本，形如 `{"abi":10001,"protocol":1}`。
    public var version: String {
        String(decoding: read { fuya_core_version($0, $1) }, as: UTF8.self)
    }

    public func submit(_ body: [String: Any]) throws -> [CoreCommand] {
        guard let handle else { throw RustCoreError.handleUnavailable }
        let data = try JSONSerialization.data(withJSONObject: ["v": 1, "body": body])
        var err = [CChar](repeating: 0, count: 512)
        let rc = data.withUnsafeBytes { raw in
            fuya_core_submit_event(handle, raw.bindMemory(to: CChar.self).baseAddress, data.count, &err, err.count)
        }
        if rc != FUYA_OK {
            let reason = String(decoding: err.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw RustCoreError.rejected(reason)
        }
        let out = read { fuya_core_poll_commands(handle, $0, $1) }
        let list = (try? JSONSerialization.jsonObject(with: out)) as? [[String: Any]] ?? []
        return list.map(Self.decode)
    }

    public func snapshot() -> Data? {
        guard let handle else { return nil }
        let d = read { fuya_core_snapshot(handle, $0, $1) }
        return d.isEmpty ? nil : d
    }

    /// 两段式读取：先问长度，再取内容。
    private func read(_ call: (UnsafeMutablePointer<CChar>?, Int) -> Int32) -> Data {
        let needed = call(nil, 0)
        guard needed > 0 else { return Data() }
        var buf = [CChar](repeating: 0, count: Int(needed))
        let n = call(&buf, buf.count)
        guard n > 0, n <= needed else { return Data() }
        return buf.withUnsafeBytes { Data($0.prefix(Int(n) - 1)) }
    }

    private static func decode(_ o: [String: Any]) -> CoreCommand {
        let payload = o["payload"] as? [String: Any] ?? [:]
        func parse<T: Decodable>(_ v: Any?) -> T? {
            guard let v, let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        switch o["type"] as? String {
        case "dispatch":
            guard let id = o["actionId"] as? String, let target: Target = parse(o["boundTarget"]) else { break }
            return .dispatch(.init(
                actionId: id, verb: o["verb"] as? String ?? "", target: target,
                params: o["params"] as? [String: String] ?? [:],
                corrId: (o["corrId"] as? NSNumber)?.uint64Value ?? 0,
                expectedEffect: o["expectedEffect"] as? String ?? ""
            ))
        case "cancel":
            return .cancel
        case "scheduleTimer":
            return .timer(id: (o["timerId"] as? NSNumber)?.uint64Value ?? 0, fireAt: (o["fireAt"] as? NSNumber)?.doubleValue ?? 0)
        case "askUser" where o["kind"] as? String == "confirm":
            guard let id = payload["actionId"] as? String, let hash = payload["confirmHash"] as? String else { break }
            return .confirm(.init(actionId: id, hash: hash, reason: (payload["reasons"] as? [String])?.first ?? ""))
        case "emitUI" where o["view"] as? String == "report":
            if let r: TaskReport = parse(payload) { return .report(r) }
        case "emitUI" where payload["phase"] as? String == "settled":
            if let r: CoreCommand.Settled = parse(payload) { return .settled(r) }
        case "emitUI" where payload["instrRev"] != nil:
            return .revision((payload["instrRev"] as? NSNumber)?.uint64Value ?? 0)
        case "emitUI" where o["view"] as? String == "preview":
            return .gate(.init(
                actionId: payload["actionId"] as? String ?? "", outcome: payload["outcome"] as? String ?? "",
                reasonCode: payload["reasonCode"] as? String ?? "", reason: (payload["reasons"] as? [String])?.first ?? "",
                riskClass: payload["riskClass"] as? String ?? ""
            ))
        default: break
        }
        return .other(o["type"] as? String ?? "")
    }
}
