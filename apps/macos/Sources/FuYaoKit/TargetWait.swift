import Foundation

/// A one-use shortcut for waiting *after* a verified result. It cannot bind
/// a control, issue an action, mask a node or establish task completion.
struct TargetWait: Sendable {
    enum Result: Sendable { case field(String), draft }
    struct Reading: Sendable {
        let sample: SceneSample?
        var nodes: [SceneNode]
        var frames: [CGRect]
        var target: Int
        var partial = false
    }

    let result: Result
    let verified: SceneSample
    let passiveIDs: Set<String>

    /// Three complete reads. Only a small number of already moving numeric
    /// labels may differ. All text, including those labels, reaches the model.
    func stable(_ a: Reading, _ b: Reading, _ c: Reading, now: UInt64) -> Bool {
        guard verified.valid, let x = a.sample, let y = b.sample, let z = c.sample,
              follows(x,verified), follows(y,x), follows(z,y),
              y.capturedAt - x.capturedAt >= 25, z.capturedAt - y.capturedAt >= 25,
              z.capturedAt - x.capturedAt >= 60, now >= z.capturedAt,
              now - z.capturedAt <= 250, now - verified.capturedAt <= 800,
              !a.partial, !b.partial, !c.partial, (2...1000).contains(a.nodes.count),
              a.nodes.count == b.nodes.count, a.nodes.count == c.nodes.count,
              a.nodes.count == a.frames.count, a.frames == b.frames, b.frames == c.frames,
              a.target > 0, a.target == b.target, b.target == c.target,
              a.nodes.indices.contains(a.target), a.nodes.first?.role == "AXWindow",
              a.frames[0].isUsable, a.frames[a.target].isUsable,
              a.frames[0].contains(a.frames[a.target]) else { return false }
        let target = a.nodes[a.target]
        guard target.shown, target.enabled, !target.secret else { return false }
        switch result {
        case .field(let value):
            guard target.edit, !value.isEmpty, target.value.utf8.elementsEqual(value.utf8) else { return false }
        case .draft:
            guard target.role == "AXButton", target.press else { return false }
        }

        var counters = 0
        let protected = a.frames[a.target].insetBy(dx:-16,dy:-16)
        for i in a.nodes.indices {
            let first = a.nodes[i], next = b.nodes[i], last = c.nodes[i]
            if i > 0 {
                guard let parent = first.parent, (0..<i).contains(parent) else { return false }
            }
            switch first.role {
            case "AXDialog", "AXSheet", "AXMenu", "AXPopover", "AXAlert", "AXBusyIndicator", "AXVisualText": return false
            default: break
            }
            if Self.equal(first,next) && Self.equal(next,last) { continue }
            guard i != a.target, counters < 4, first.role == "AXStaticText",
                  !first.ident.isEmpty, passiveIDs.contains(first.ident),
                  a.nodes.lazy.filter({ $0.ident == first.ident }).prefix(2).count == 1,
                  !first.edit, !first.press, !first.secret, !first.focused, first.shown,
                  first.parent == 0, a.frames[i].isUsable, !protected.intersects(a.frames[i]),
                  a.frames[0].contains(a.frames[i]), Self.advancing(first,next,last) else { return false }
            counters += 1
        }
        return counters > 0
    }

    private func follows(_ new: SceneSample, _ old: SceneSample) -> Bool {
        new.valid && new.frameId > old.frameId && new.capturedAt >= old.capturedAt
            && new.windowId == old.windowId && new.instance == old.instance
            && new.focusEpoch == old.focusEpoch && new.maskRev == old.maskRev
    }

    private static func equal(_ a: SceneNode, _ b: SceneNode) -> Bool {
        a == b && a.value.utf8.elementsEqual(b.value.utf8) && a.label.utf8.elementsEqual(b.label.utf8)
            && a.ident.utf8.elementsEqual(b.ident.utf8)
    }

    private static func advancing(_ a: SceneNode, _ b: SceneNode, _ c: SceneNode) -> Bool {
        var match = a
        match.value = b.value
        if a.label == a.value { match.label = b.value }
        guard equal(match,b) else { return false }
        match.value = c.value
        if a.label == a.value { match.label = c.value }
        guard equal(match,c), let x = counter(a.value), let y = counter(b.value), let z = counter(c.value) else { return false }
        return x < y && y < z || x > y && y > z
    }

    private static func counter(_ text: String) -> UInt64? {
        guard (1...18).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt64(text)
    }
}
