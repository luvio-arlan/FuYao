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
    public struct Dispatch: Sendable, Decodable {
        public let actionId: String
        public let verb: String
        public let target: Target
        public let params: [String: String]
        public let corrId: UInt64
        public let expectedEffect: String
        var permit: ControlPermit?
        private enum CodingKeys: String, CodingKey {
            case actionId, verb, params, corrId, expectedEffect
            case target = "boundTarget"
        }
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

        var requiresNewTarget: Bool {
            ["confirmation_expired", "stale_observation", "target_moved"].contains(reasonCode ?? "")
        }

        var stopNote: String {
            if requiresNewTarget {
                return L("窗口、焦点或内容已变化，刚才的确认已失效。请重新核对目标。",
                         "The window, focus or contents changed. Check the target again before confirming.")
            }
            if reasonCode == "stale_instruction" {
                return L("你改了主意，这一步没有执行", "Skipped after your correction")
            }
            return L("没有执行", "No action taken")
        }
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
    private var requiresPermit = false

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

    private struct Claim: Encodable {
        struct Payload: Encodable {
            let type = "dispatch", mode = "background"
            let actionId, verb: String
            let boundTarget: Target
            let params: [String:String]
            let corrId: UInt64
            let expectedEffect: String
        }
        struct Body: Encodable {
            let type = "claimControl"
            let taskId: String
            let permit: ControlPermit
            let payload: Payload
            let ts: UInt64
        }
        let v = 1
        let body: Body
    }

    /// A grant exists only on a successful synchronous submit. It is never
    /// buffered in poll_commands where it could survive another user turn.
    func claim(_ d: CoreCommand.Dispatch, at now: UInt64) -> Bool {
        guard requiresPermit, let p = d.permit, p.matches(d), p.issuedAt <= now, now < p.expiresAt else { return false }
        let payload = Claim.Payload(actionId:d.actionId, verb:d.verb, boundTarget:d.target,
                                    params:d.params, corrId:d.corrId, expectedEffect:d.expectedEffect)
        let claim = Claim(body:.init(taskId:p.taskId, permit:p, payload:payload, ts:now))
        do {
            try transmit(JSONEncoder().encode(claim))
            return true
        } catch { return false }
    }

    private func transmit(_ data: Data) throws {
        guard let handle else { throw RustCoreError.handleUnavailable }
        var err = [CChar](repeating: 0, count: 512)
        let rc = data.withUnsafeBytes { raw in
            fuya_core_submit_event(handle, raw.bindMemory(to: CChar.self).baseAddress, data.count, &err, err.count)
        }
        if rc != FUYA_OK {
            let reason = String(decoding: err.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw RustCoreError.rejected(reason)
        }
    }

    public func submit(_ body: [String: Any]) throws -> [CoreCommand] {
        guard let handle else { throw RustCoreError.handleUnavailable }
        let data = try JSONSerialization.data(withJSONObject: ["v": 1, "body": body])
        try transmit(data)
        let out = read { fuya_core_poll_commands(handle, $0, $1) }
        if body["type"] as? String == "startControl" { requiresPermit = true }
        guard let list = try JSONSerialization.jsonObject(with: out) as? [[String: Any]] else {
            throw RustCoreError.rejected(L("核心回复格式不符，已停止操作", "Invalid core response. Action stopped."))
        }
        return try list.map { try Self.decode($0, requiresPermit: requiresPermit) }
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

    static func decode(_ o: [String: Any], requiresPermit: Bool) throws -> CoreCommand {
        let payload = o["payload"] as? [String: Any] ?? [:]
        func parse<T: Decodable>(_ v: Any?) -> T? {
            guard let v, JSONSerialization.isValidJSONObject(v),
                  let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        switch o["type"] as? String {
        case "controlDispatch":
            guard let inner = o["dispatch"] as? [String: Any], inner["type"] as? String == "dispatch",
                  var d: CoreCommand.Dispatch = parse(inner), let permit: ControlPermit = parse(o["permit"]),
                  permit.matches(d) else {
                throw RustCoreError.rejected(L("操作许可与任务不符，已停止", "Action permit mismatch. Stopped."))
            }
            d.permit = permit
            return .dispatch(d)
        case "dispatch":
            guard !requiresPermit, let d: CoreCommand.Dispatch = parse(o) else {
                throw RustCoreError.rejected(L("操作许可缺失，已停止", "Missing action permit. Stopped."))
            }
            return .dispatch(d)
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
