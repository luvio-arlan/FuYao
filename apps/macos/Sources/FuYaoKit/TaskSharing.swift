import Foundation

extension TaskEngine {
    /// 要发给谁、发什么。用户点头之前，一个字节都不会出去。
    public struct Consent: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let model: String, name: String, host: String
        public let screen: Bool, image: Bool, notes: Bool
        public let windows: [String], files: [String]
        public let masked: [String]
        public let canAskWithoutContext: Bool
        public enum WindowReview: String, Sendable { case changed, unbound }
        public internal(set) var windowReview: WindowReview? = nil
        /// 前几句说过的话和做过的事。
        public internal(set) var history = false
        public internal(set) var preview: Data? = nil
        public internal(set) var search: SearchDisclosure? = nil
    }

    public enum ConsentAnswer: Sendable { case once, always, wordsOnly, no }

    func permit(_ p: ModelProfile, files: AttachmentScope, canAskWithoutContext: Bool) async throws -> ConsentAnswer {
        try Task.checkCancellation()
        let d = try brain.call("disclose")
        guard d["needed"] as? Bool == true else { return .once }
        let scope = Set(d["scope"] as? [String] ?? [])
        let session = models.session
        let image = d["newImage"] as? Bool == true
        let card = Consent(
            model: p.short, name: p.displayName, host: p.host, screen: scope.contains("screen"), image: image, notes: scope.contains("notes"),
            windows: d["windows"] as? [String] ?? [], files: d["files"] as? [String] ?? [],
            masked: (d["masked"] as? [[String: Any]] ?? []).compactMap { m in
                guard let k = m["kind"] as? String, let n = m["count"] as? Int else { return nil }
                let labels = ["手机号":"phone number", "邮箱":"email", "身份证号":"ID", "银行卡号":"card", "密钥":"key"]
                return L("\(n) 个\(k)", "\(n) × \(labels[k] ?? "sensitive value")")
            },
            canAskWithoutContext: canAskWithoutContext && !scope.isDisjoint(with: ["screen", "files", "notes", "history"]),
            windowReview: (d["windowReview"] as? String).flatMap { Consent.WindowReview(rawValue: $0) },
            history: scope.contains("history"), preview: nextImage
        )
        let a = try await requestConsent(card)
        switch a {
        case .always, .once:
            // A file can change while the user reads the disclosure.
            try await files.verify()
            try Task.checkCancellation()
            guard models.session == session, models.active?.id == p.id else { throw CancellationError() }
            try brain.call("consent", ["granted": true])
            if a == .always { models.rememberConsent(p.id, image: image, session: session) }
            ledger.log("egress_allowed", ["always": a == .always])
        case .wordsOnly, .no: break
        }
        return a
    }

    /// Install the prompt and waiter together. Only its owner can consume or clear it.
    func requestConsent(_ card: Consent) async throws -> ConsentAnswer {
        try Task.checkCancellation()
        guard consent == nil, consentReply == nil else { throw CancellationError() }
        phase = .asking
        ledger.trace("wait_begin")
        let id = card.id
        let decision: ConsentAnswer = await withTaskCancellationHandler {
            await withCheckedContinuation {
                consentReply = $0
                consent = card
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.consent?.id == id else { return }
                self.reply(.no)
            }
        }
        try Task.checkCancellation()
        return decision
    }

    /// The button may belong to a view that is already leaving the screen.
    public func reply(_ decision: ConsentAnswer, to id: Consent.ID) {
        guard consent?.id == id else { return }
        if decision == .no { stop() }
        else { reply(decision) }
    }

    /// Synchronous voice, keyboard and stop events already refer to the live turn.
    func reply(_ decision: ConsentAnswer) {
        guard let card = consent, let waiter = consentReply else { return }
        if decision == .wordsOnly, !card.canAskWithoutContext, card.search == nil { return }
        ledger.trace("wait_end")
        consentReply = nil
        consent = nil
        nextImage = nil
        if decision == .no {
            talking = false
            _ = try? brain.call("consent", ["granted": false])
            _ = try? brain.call("clear")
        }
        let onceOnly = card.search != nil || !card.files.isEmpty
        waiter.resume(returning: onceOnly && decision == .always ? .once : decision)
    }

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
