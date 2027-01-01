import Foundation

extension TaskEngine {
    enum Payload: String { case model = "model_body", search = "search_terms", speech = "voice_message" }
    enum Authority: String { case session, standing, search, speech }

    /// One single-use receipt per permitted outbound request. The capability
    /// decision happens in the core, search prompt or opt-in voice settings.
    /// A nonce correlates local events without persisting content identifiers.
    @MainActor final class Transmission {
        private let owner: String?
        private let revision: UInt64
        private let generation: UInt64?
        private let turn, epoch: Int
        private let fields: [String: String]
        private var sent = false

        init(_ engine: TaskEngine, _ kind: Payload, provider: String, policy: Authority) {
            owner = engine.taskId
            revision = engine.rev
            generation = engine.deliveryGate.sharingGeneration()
            turn = engine.turn
            epoch = engine.stops
            fields = ["scope_hash": UUID().uuidString, "provider": provider, "bytes_class": kind.rawValue,
                      "policy": policy.rawValue]
            engine.ledger.log("consent", fields)
        }

        func dispatch(_ engine: TaskEngine, bytes: Int) throws {
            try Task.checkCancellation()
            guard !sent, engine.taskId == owner, engine.rev == revision, engine.stops == epoch, engine.turn == turn,
                  let generation, generation == engine.deliveryGate.sharingGeneration(),
                  bytes > 0 else { throw CancellationError() }
            sent = true
            var event: [String: any Sendable] = fields
            event["bytes"] = bytes
            engine.egressBytes += bytes
            engine.ledger.log("egress", event)
        }
    }

    func modelTransmission(_ model: ModelProfile, request: [String: Any]) throws -> Transmission? {
        let value = request["authorization"] as? String
        if model.local, value == "local" { return nil }
        guard !model.local, let raw = value, let policy = Authority(rawValue: raw),
              policy == .session || policy == .standing else {
            throw Brain.Refusal(text: L("模型权限有变化，已停止发送。", "Model permissions changed. The request was stopped."))
        }
        return Transmission(self, .model, provider: model.plan ? "chatgpt" : model.dialect.rawValue, policy: policy)
    }
}
