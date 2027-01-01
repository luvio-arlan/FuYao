import AppKit

/// 控件树全不全，拿画面对账，不数个数。播放器常常给出几十个有名字的链接，偏偏漏了搜索框。
struct Audit {
    private let window: String, size: CGSize, count: Int, at: Double
    /// 画面上有的，控件树说不全。
    let short: Bool

    init(_ shot: Scan.Shot, short: Bool) {
        (window, size, count, at) = (shot.windowKey + shot.window, shot.frames.first?.size ?? .zero, shot.elements.count, Ledger.now)
        self.short = short
    }

    /// 刚对过、对得上，窗口也没怎么变，就不用再看画面。
    @MainActor func clears(_ s: Scan.Shot) -> Bool {
        !short && Ledger.now - at < 20_000 && window == s.windowKey + s.window && size == s.frames.first?.size
            && abs(s.elements.count - count) * 5 <= max(count, 10)
    }
}

/// 模型拿主意时看到的样子。
struct Basis {
    /// 那时给它看过画面。
    let pictured: Bool
    private let original: Scan.Shot
    private let visual: [WindowWords.Word]
    private let window: String, size: CGSize, names: Set<String>

    init(_ shot: Scan.Shot, _ words: [WindowWords.Word], pictured: Bool) {
        original = shot
        visual = words
        (window, size, names, self.pictured) = (shot.windowKey, shot.frames.first?.size ?? .zero, Self.names(shot, words), pictured)
    }

    /// The Rust publication knows which stable ID occupied which slot at request
    /// time. Only the host can check that the AX objects behind both slots agree.
    func matches(_ reply: [String: Any], shot: Scan.Shot, words: [WindowWords.Word]) -> Bool {
        guard let issued = original.sample, issued.agrees(with: reply["issuedSample"]),
              let live = shot.sample, live.agrees(with: reply["sample"]),
              !original.stale, !shot.stale, live.instance == issued.instance, live.windowId == issued.windowId,
              let before = original.windowRef, let now = shot.windowRef, CFEqual(before,now) else { return false }
        func same(_ old: Int?, _ new: Int) -> Bool {
            guard let old, old >= 0, new >= 0 else { return false }
            if original.elements.indices.contains(old) {
                return original.refs.indices.contains(old) && shot.refs.indices.contains(new)
                    && shot.elements.indices.contains(new) && CFEqual(original.refs[old], shot.refs[new])
            }
            let a = old - original.elements.count, b = new - shot.elements.count
            return visual.indices.contains(a) && words.indices.contains(b) && visual[a].matches(words[b])
        }
        if let raw = (reply["target"] as? [String: Any])?["raw"] as? Int {
            guard same(reply["issuedRaw"] as? Int, raw) else { return false }
        } else if let verb = reply["verb"] as? String, verb == "type" || verb == "press_key" {
            guard live.focusEpoch == issued.focusEpoch else { return false }
        }
        if let end = (reply["params"] as? [String: String])?["onto"] {
            guard let raw = Int(end), same(reply["issuedOnto"] as? Int, raw) else { return false }
        }
        return true
    }

    private static func names(_ shot: Scan.Shot, _ words: [WindowWords.Word]) -> Set<String> {
        Set((shot.elements.dropFirst().filter { $0.shown && !$0.secret }.map { $0.label.isEmpty ? $0.value : $0.label } + words.map(\.text))
            .filter { $0.contains(where: \.isLetter) }.map { String($0.prefix(40)) })
    }

    /// 换了窗口、改了大小，或者原来的东西大半不见了。
    func turned(_ shot: Scan.Shot, _ words: [WindowWords.Word]) -> Bool {
        let now = shot.frames.first?.size ?? .zero
        if window != shot.windowKey || abs(now.width - size.width) > 2 || abs(now.height - size.height) > 2 { return true }
        guard names.count >= 6 else { return false }
        return names.intersection(Self.names(shot, words)).count * 5 < names.count * 3
    }
}

extension Basis {
    /// A location belongs to the image used for this decision. The page
    /// heuristic can discard a plan early, but can never validate a target.
    private func sameCanvas(_ shot: Scan.Shot) -> Bool {
        guard pictured, !original.partial, !shot.partial, !original.stale, !shot.stale,
              let before = original.sample, let now = shot.sample, before.sameContext(as: now),
              before.capturedAt <= now.capturedAt, original.pid == shot.pid,
              let first = original.windowRef, let last = shot.windowRef, CFEqual(first, last),
              let bounds = original.frames.first, bounds.isUsable, shot.frames.first == bounds
        else { return false }
        return true
    }

    func saw(_ word: VisualWord, in shot: Scan.Shot) -> Bool {
        guard sameCanvas(shot), let bounds = original.frames.first else { return false }
        return word.present(at: word.center, among: visual, window: word.id, bounds: bounds, masks: [])
    }

    func sawControl(_ raw: Int, in shot: Scan.Shot) -> Bool {
        guard sameCanvas(shot), shot.refs.indices.contains(raw), shot.frames.indices.contains(raw),
              shot.elements.indices.contains(raw), let identity = shot.guideIdentity(raw),
              let i = original.refs.firstIndex(where: { CFEqual($0, shot.refs[raw]) }),
              original.elements.indices.contains(i), original.frames.indices.contains(i),
              original.stamps[i] != nil, original.guideIdentity(i) == identity,
              original.frames[i] == shot.frames[raw], original.displayFrame(i) == shot.displayFrame(raw)
        else { return false }
        let a = original.elements[i], b = shot.elements[raw]
        guard a.shown, a.enabled, !a.secret, b.shown, b.enabled, !b.secret,
              a.press == b.press, a.edit == b.edit, a.press || a.edit,
              a.label.utf8.elementsEqual(b.label.utf8), a.value.utf8.elementsEqual(b.value.utf8)
        else { return false }
        func unique(_ scene: Scan.Shot, _ slot: Int) -> Bool {
            let rect = scene.displayFrame(slot)
            return rect.isUsable && !scene.elements.indices.contains { j in
                let other = scene.elements[j]
                return j != slot && other.shown && (other.press || other.edit) && scene.displayFrame(j) == rect
            }
        }
        return unique(original, i) && unique(shot, raw)
    }
}

extension Scan.Shot {
    /// 画面上的这个字，控件树里说得出来。
    func explains(_ w: WindowWords.Word) -> Bool {
        guard let window = frames.first else { return false }
        let c = CGPoint(x: w.rect.midX, y: w.rect.midY), big = window.width * window.height * 0.2
        return elements.indices.dropFirst().contains { i in
            let e = elements[i]
            guard e.shown, !(e.label.isEmpty && e.value.isEmpty) else { return false }
            let f = displayFrame(i)
            guard f.isUsable, f.insetBy(dx: -4, dy: -4).contains(c) else { return false }
            return f.width * f.height < big || e.value.contains(w.text) || e.label.contains(w.text)
        }
    }
}
