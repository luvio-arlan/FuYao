import CoreFFI
import Foundation

/// 智能体内核（Core/crates/agent）的持有者。只在主线程用；协议、脱敏、差量、学习都在内核里，这里只转述。
@MainActor
final class Brain {
    struct Refusal: LocalizedError { let text: String; var errorDescription: String? { text } }

    private let handle: OpaquePointer?
    init() { handle = fuya_agent_create() }
    private init(_ h: OpaquePointer?) { handle = h }
    /// 一模一样的一份，拿去先看先想，这一份不受影响。
    func fork() -> Brain { Brain(fuya_agent_fork(handle)) }
    isolated deinit { fuya_agent_destroy(handle) }

    private func take(_ p: UnsafeMutablePointer<CChar>?) -> Any? {
        guard let p else { return nil }
        defer { fuya_string_free(p) }
        return try? JSONSerialization.jsonObject(with: Data(bytes: p, count: strlen(p)), options: .fragmentsAllowed)
    }

    @discardableResult
    func call(_ op: String, _ args: [String: Any] = [:]) throws -> [String: Any] {
        var body = args
        body["op"] = op
        return try send(JSONSerialization.data(withJSONObject: body))
    }

    private func send(_ data: Data) throws -> [String: Any] {
        try data.withUnsafeBytes { try envelope(fuya_agent_call(handle, $0.bindMemory(to: CChar.self).baseAddress, data.count)) }
    }

    private func envelope(_ reply: UnsafeMutablePointer<CChar>?) throws -> [String: Any] {
        guard let r = take(reply) as? [String: Any] else {
            throw Refusal(text: L("无法读取操作结果。", "Could not read the action result."))
        }
        if let e = r["error"] as? String { throw Refusal(text: e) }
        // 标量和数组也统一从 `ok` 里取。
        return r["ok"] as? [String: Any] ?? r
    }

    func observe(_ frame: ObservationFrame) throws -> [String: Any] {
        let result = try frame.bytes.withUnsafeBufferPointer {
            try envelope(fuya_agent_observe(handle, $0.baseAddress, $0.count))
        }
        if let sample = frame.sample, !sample.agrees(with: result["sample"]) {
            throw ObservationFrame.Invalid.sample
        }
        return result
    }

    #if !FUYAO_PORTABLE
    func observe(_ shot: Scan.Shot) throws -> [String: Any] {
        try observe(ObservationFrame(shot))
    }
    #endif

    /// 网络收到多少就送多少，换回事件。
    func feed(_ data: Data) -> [[String: Any]] {
        data.withUnsafeBytes { take(fuya_agent_feed(handle, $0.bindMemory(to: CChar.self).baseAddress, data.count)) } as? [[String: Any]] ?? []
    }
}

/// 学会的一件事。
public struct Habit: Identifiable, Equatable, Sendable {
    public let id: String, example: String
    public let steps: Int, wins: Int
}
