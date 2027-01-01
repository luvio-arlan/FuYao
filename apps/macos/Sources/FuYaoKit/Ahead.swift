import Foundation

/// 话还没说完就先准备：停顿一小会儿，就拿内核的副本先看一眼界面，先把请求发出去。
/// 整句定稿以后，只有内容一样才接着用这份回答，差一个字就丢掉重来。
/// 动作从来不在这里做，都等用户说完。
@MainActor
final class Ahead {
    /// 那扇窗的画面也要给模型看时，不先发：两次截图不会一字不差，白费流量。
    var painted = false
    private var body = "", profile: ModelProfile?
    private var stream: LocalRunner.Stream?
    private var job: Task<Void, Never>?
    private var tries = 0

    /// 每句话最多先起草两次。
    func expect(_ work: @escaping @MainActor () async throws -> (ModelProfile, String, LocalRunner.Stream)?) {
        drop()
        guard tries < 2 else { return }
        job = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self else { return }
            self.tries += 1
            self.painted = false
            guard let (p, body, stream) = try? await work() else { return }
            if Task.isCancelled { return Self.cancel(stream) }
            (self.profile, self.body, self.stream) = (p, body, stream)
        }
    }

    /// 新的一句开始了，或者这一句已经交出去了。
    func turn() { tries = 0 }

    func take(_ p: ModelProfile, _ wanted: String) -> LocalRunner.Stream? {
        defer { drop() }
        guard let s = stream, profile == p, Self.steady(body) == Self.steady(wanted) else { return nil }
        stream = nil
        return s
    }

    /// 界面上自己在跳的数字（时钟、播放进度）不算变化。只放过静态文字那几行，用户说的话和控件名一个字都不放过。
    nonisolated static func steady(_ body: String) -> String {
        body.replacing(#/(\\n[~+ ]*e\d+ 文字 )((?:[^\\"]|\\[^n"])*)/#) { String($0.output.1) + $0.output.2.replacing(#/\d+/#, with: "0") }
    }

    func drop() {
        job?.cancel()
        job = nil
        if let s = stream { Self.cancel(s) }
        (stream, profile, body) = (nil, nil, "")
    }

    private static func cancel(_ s: LocalRunner.Stream) {
        Task { for try await _ in s {} }.cancel()
    }
}

extension TaskEngine {
    /// 听到的半句暂时没再变。只在没有别的事、模型已经长期许可过、而且这句话明摆着要交给模型时才先起草。
    func anticipate(_ partial: String) {
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4, !busy, !importing, question == nil, confirmation == nil, consent == nil, materials.isEmpty, webResults.isEmpty,
              scopeLock == nil, !textOnly, numbers.isEmpty, walk == nil, let p = models.active, !p.onDevice, p.local || p.trusted,
              goesToModel(text) else { return ahead.drop() }
        ahead.expect { [weak self] in try await self?.draft(text, p) }
    }

    private func goesToModel(_ text: String) -> Bool {
        guard Skills.voiceDraft(text).isEmpty, let t = try? Skills.resolve(text, context, previous: interaction), t.scope == .auto else { return false }
        return !t.parsed.unresolved.isEmpty || Self.looksUp(t.parsed) && !Self.online(text)
    }

    private func draft(_ text: String, _ p: ModelProfile) async throws -> (ModelProfile, String, LocalRunner.Stream)? {
        try p.validate()
        let b = brain.fork()
        let c = try b.call("configure", ["profile": p.wire, "trusted": p.trusted, "watches": p.watches == true, "mask": models.mask])
        let fresh = !talking || c["restarted"] as? Bool == true || !conversationFiles.isEmpty
        let sees = actuator.workingApp.map { AX.may($0.bundleIdentifier) } ?? false
        if sees { try await look(settle: false, into: b) }
        guard !(ahead.painted && p.vision) else { return nil }
        try Task.checkCancellation()
        try b.call("begin", opening(text, mode: .auto, hint: recall(text)?.outline ?? "", fresh: fresh, screen: sees, spoken: true))
        guard try b.call("disclose")["needed"] as? Bool != true else { return nil }
        let r = try b.call("request")
        guard let body = r["body"] as? String else { return nil }
        let ticket = try modelTransmission(p, request: r)
        let stream = try await models.response(p, request: r, body: Data(body.utf8), refresh: false) { n in try ticket?.dispatch(self, bytes: n) }
        ledger.log("model_ahead", ["bytes": body.utf8.count])
        return (p, body, stream)
    }
}
