import AppKit

/// 指哪打哪。模型说了大概在哪，这里把它落到那个东西的正中间：
/// 1. 名字独一份，就按本机读到的位置；2. 眼力量过、点又正好落在一个控件上，直接用；
/// 3. 其余的都放大再看一遍，从编好号的候选里挑。没看到就如实说没有，不硬点。
extension TaskEngine {
    /// 模型说的坐标，换成屏幕上的一点。
    func placed(_ x: Double, _ y: Double, in window: CGRect) -> CGPoint {
        // 没量过眼力时，大于 1000 的只能是按图上的像素说的。
        let side = 1280 / max(window.width, window.height)
        let share = models.active?.sight.map { $0.place(x, y) } ?? (x > 1000 || y > 1000
            ? CGPoint(x: min(1, x / (window.width * side)), y: min(1, y / (window.height * side))) : CGPoint(x: x / 1000, y: y / 1000))
        return CGPoint(x: window.minX + window.width * share.x, y: window.minY + window.height * share.y)
    }

    func checkVisual(_ anchor: Actuator.Window, _ rect: CGRect, _ shot: Scan.Shot,
                     _ frame: WindowCapture.Frame?) throws {
        try Task.checkCancellation()
        guard let sample = shot.sample, seenShot?.sample == sample, anchor.app == actuator.workingApp,
              anchor.matches(shot), LiveScene.current(sample) else { throw AX.Failure.changed }
        if let frame {
            guard let token = frame.evidence?.token, seenFrame?.evidence?.token == token,
                  frame.bounds == rect, frame.matches(shot, in: anchor),
                  seenWords.allSatisfy({ $0.id == frame.id }) else { throw AX.Failure.changed }
        } else {
            guard seenFrame == nil, seenWords.isEmpty, basis?.pictured != true, !DesktopSession.unavailable,
                  anchor.current(), AX.frame(anchor.window) == rect else { throw AX.Failure.changed }
        }
    }

    func pinpoint(_ x: Double, _ y: Double, note: String, in window: CGRect, _ shot: Scan.Shot,
                  anchor: Actuator.Window) async throws -> Aim? {
        let frame = seenFrame
        let check: @MainActor () throws -> Void = { try self.checkVisual(anchor, window, shot, frame) }
        return try await locate(x, y, note: note, in: window, shot, frame: frame,
                                words: seenWords, check: check) { _, _, marks, image, profile in
            let question = self.about(note, marks)
            guard let answer = try await self.sideQuestion(question, image, profile, chart: false, check: check)
            else { return nil }
            return Glance.read(answer)
        }
    }

    /// The geometry exercise supplies its own artificial board and answerer.
    /// Only pinpoint() connects this calculation to a live window.
    func locate(_ x: Double, _ y: Double, note: String, in window: CGRect, _ shot: Scan.Shot,
                frame: WindowCapture.Frame?, words: [WindowWords.Word],
                check: @MainActor () throws -> Void,
                ask: @MainActor (String, CGRect, [Eyes.Mark], Data, ModelProfile) async throws -> Glance?) async throws -> Aim? {
        try check()
        let p = models.active, sight = p?.sight
        let guess = placed(x, y, in: window)
        let all: [Eyes.Mark]
        if let token = frame?.evidence?.token, let kept = seenMarks, kept.token == token {
            all = kept.list
        } else {
            all = await Task.detached(priority: .userInitiated) { Eyes.marks(shot, words, frame, in: window) }.value
            try check()
            if let token = frame?.evidence?.token { seenMarks = (token, all) }
        }
        if let m = Eyes.named(note, all, near: guess, reach: max(window.width, window.height) * 0.3) { return settle(Aim(point: m.center, mark: m), from: guess) }
        let under = Eyes.snap(guess, all)
        if sight?.level == .sharp, let m = under, m.kind != .icon || m.rect.contains(guess) { return settle(Aim(point: m.center, mark: m), from: guess) }
        guard let p, p.vision, let frame, !note.isEmpty else { return settle(Aim(point: under?.center ?? guess, mark: under), from: guess) }

        var at = guess, zoom = sight?.share ?? 0.4, asked = 0
        while asked < 4 {
            try Task.checkCancellation()
            let area = Eyes.area(around: at, share: zoom, in: window)
            let here = all.filter { area.contains($0.center) }.sorted { hypot($0.center.x - at.x, $0.center.y - at.y) < hypot($1.center.x - at.x, $1.center.y - at.y) }.prefix(zoom >= 1 ? 40 : 18).map { $0 }
            let image = await Task.detached(priority: .userInitiated) { Eyes.tagged(frame.image, bounds: frame.bounds, area: area, marks: here).flatMap { Eyes.jpeg($0) } }.value
            try check()
            guard let image else { break }
            asked += 1
            let answered = try await ask(note, area, here, image, p)
            try check()
            guard let said = answered else { break }
            switch said {
            case .mark(let n) where here.indices.contains(n - 1):
                return settle(Aim(point: here[n - 1].center, mark: here[n - 1], asked: asked), from: guess)
            case .spot(let q):
                let r = sight?.place(q.x, q.y) ?? CGPoint(x: min(1, q.x / 1000), y: min(1, q.y / 1000))
                let hit = CGPoint(x: area.minX + area.width * r.x, y: area.minY + area.height * r.y)
                if let m = Eyes.snap(hit, here) { return settle(Aim(point: m.center, mark: m, asked: asked), from: guess) }
                // 没有候选可以对照，就再放大一次；两次说的是同一处才算数。
                if zoom <= 0.3 || hypot(hit.x - at.x, hit.y - at.y) < 8 { return settle(Aim(point: hit, mark: nil, asked: asked), from: guess) }
                (at, zoom) = (hit, max(0.2, zoom * 0.5))
            case .absent:
                guard zoom < 1 else { return nil }
                // 这一块里没有，往外看。看过整个窗口还没有，就是没有。
                zoom = zoom < 0.5 ? 0.7 : 1
            default: return settle(Aim(point: under?.center ?? guess, mark: under, asked: asked), from: guess)
            }
        }
        return settle(Aim(point: under?.center ?? at, mark: under, asked: asked), from: guess)
    }

    private func settle(_ a: Aim, from guess: CGPoint) -> Aim {
        ledger.log("aimed", ["asked": a.asked, "off": Int(hypot(a.point.x - guess.x, a.point.y - guess.y)), "on": a.mark.map { "\($0.kind)" } ?? "spot"])
        return a
    }

    private func about(_ note: String, _ marks: [Eyes.Mark]) -> String {
        let list = marks.enumerated().map { i, m in
            "\(i + 1) " + (m.name.isEmpty ? m.kind == .icon ? L("图标", "icon") : L("没有名字的控件", "unnamed control") : "「\(m.name.prefix(24))」")
        }.joined(separator: L("，", ", "))
        return L("目标：\(note)\n标号：\(list.isEmpty ? "没有" : list)", "Target: \(note)\nTags: \(list.isEmpty ? "none" : list)")
    }

    /// 拿内核的副本单独问一句，不进正在进行的对话。图只用已经许可过的那一张。
    private func sideQuestion(_ text: String, _ image: Data, _ p: ModelProfile, chart: Bool,
                              check: (@MainActor () throws -> Void)? = nil) async throws -> String? {
        guard chart || check != nil else { throw AX.Failure.changed }
        try check?()
        let b = brain.fork(), begun = Ledger.now
        do {
            try b.call("glance", ["text": text, "images": [image.base64EncodedString()], "chart": chart])
            let r = try b.call("request")
            guard let body = r["body"] as? String else { return nil }
            let ticket = try modelTransmission(p, request: r)
            let stream = try await models.response(p, request: r, body: Data(body.utf8), refresh: false) { n in
                try check?()
                try ticket?.dispatch(self, bytes: n)
            }
            var out = "", status = 200
            func add(_ list: [[String: Any]]) { for e in list where e["type"] as? String == "text" { out += e["text"] as? String ?? "" } }
            for try await piece in stream {
                try Task.checkCancellation()
                switch piece {
                case .status(let c): status = c
                case .data(let d): if status == 200 { add(b.feed(d)) }
                }
                if out.utf8.count > 8192 { return nil }
            }
            guard status == 200 else { return nil }
            add(try b.call("finish")["events"] as? [[String: Any]] ?? [])
            ledger.log(chart ? "sight_chart" : "glance", ["ms": Ledger.now - begun])
            return out
        } catch is CancellationError { throw CancellationError() } catch {
            try Task.checkCancellation()
            ledger.log("glance_failed", ["why": String(describing: error).prefix(80).description])
            return nil
        }
    }

    /// 第一次要看画面的时候，顺便量一次这个模型的眼力。只发一张本机画的图，不耽误手上的事。
    func measure(_ p: ModelProfile) {
        let session = models.session
        guard p.vision, p.sight == nil, models.active?.id == p.id, measuring != session else { return }
        var g = SystemRandomNumberGenerator()
        guard let (image, truth) = Eyesight.chart(&g), let data = Eyes.jpeg(image) else { return }
        measuring = session
        Task { [weak self] in
            guard let self, self.models.session == session,
                  let said = try? await self.sideQuestion("Names: " + truth.keys.sorted().joined(separator: ", "), data, p, chart: true),
                  self.models.session == session, let e = Eyesight.grade(said, truth: truth) else { return }
            self.models.measured(session, e)
            self.ledger.log("sight", ["error": e.error, "hits": e.hits])
        }
    }

    /// 两次动作之间出现过又没了的字，例如「已添加到我喜欢」。在本机认字，只把文字交给模型。
    func passing() async -> [String] {
        guard let shot = seenShot, let sample = shot.sample,
              shot.frames.count == shot.elements.count else { return [] }
        let keys = actuator.gaze.flashes(in: shot)
        guard !keys.isEmpty else { return [] }
        let secret = shot.elements.indices.filter { shot.elements[$0].secret }.map { shot.frames[$0] }
        let now = Set(seenWords.map(\.text) + shot.elements.flatMap { [$0.label, $0.value] })
        let read = await Task.detached(priority: .userInitiated) { keys.flatMap { (try? WindowWords.words($0, excluding: secret)) ?? [] } }.value
        guard !Task.isCancelled, seenShot?.sample == sample, LiveScene.current(sample),
              let app = actuator.workingApp, Actuator.Window(app)?.matches(shot) == true else { return [] }
        var told = Set<String>()
        // 换了页，旧页的字也会「消失」。只有零星几个的才是提示。
        let gone = read.map(\.text).filter { $0.count >= 3 && $0.contains(where: \.isLetter) && !now.contains($0) && told.insert($0).inserted }
        return gone.count <= 4 ? gone : []
    }
}
