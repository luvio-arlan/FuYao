import AppKit

/// 有的应用把输入框、按钮画在窗口里，却没有挂进控件树，只有按位置去问，系统才答得出来。
/// 画面上认出字的地方各问一次，答得出来的补进同一份观察：它们有真实的引用和身份，
/// 之后的绑定、确认、输入、回读和别的控件完全一样。
extension Scan {
    /// 问到的一样东西，以及它盖住的那个字。
    struct Hit {
        let element: AXUIElement, node: Raw, frame: CGRect, stamp: ControlStamp
    }

    /// 补进去，返回还只是「画面文字」的那些。
    static func adopt(_ hits: [Hit], into shot: inout Shot, words: [WindowWords.Word]) -> [WindowWords.Word] {
        guard let window = shot.frames.first, window.isUsable, !shot.partial else { return words }
        var known = Set(shot.refs), covered = [CGRect]()
        // 本来就在列表里、却没有名字的，用它身上画的字当名字。
        for i in shot.elements.indices.dropFirst() {
            let node = shot.elements[i], f = shot.frames[i]
            guard node.shown, node.press, !node.edit, !node.secret, node.label.isEmpty, shot.captions[i] == nil, f.isUsable else { continue }
            let inside = words.filter { f.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
            if (1...3).contains(inside.count) { shot.elements[i].label = inside.map(\.text).joined(separator: " ") }
        }
        for h in hits where !known.contains(h.element) {
            // 占去大半个窗口的是底板，不是控件。
            guard h.frame.isUsable, visible(h.frame, inside: window), !h.node.secret,
                  h.frame.width * h.frame.height < window.width * window.height * 0.2 else { continue }
            var node = h.node
            node.parent = 0
            node.shown = true
            let inside = words.filter { h.frame.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
            // 一个「按钮」里装着许多字，说明它是一整块内容，不能拿其中一个字当名字。
            if !node.edit, inside.count > 3 { continue }
            if node.label.isEmpty, !node.edit || node.value.isEmpty { node.label = inside.map(\.text).joined(separator: " ") }
            guard !node.label.isEmpty || node.edit, !AX.sensitiveName(node.label) else { continue }
            known.insert(h.element)
            let at = shot.elements.count
            shot.elements.append(node)
            shot.refs.append(h.element)
            shot.frames.append(h.frame)
            shot.stamps[at] = h.stamp
            if !window.contains(h.frame) { shot.fragments[at] = window.intersection(h.frame) }
            covered.append(h.frame)
        }
        return words.filter { w in !covered.contains { $0.contains(CGPoint(x: w.rect.midX, y: w.rect.midY)) } }
    }

    /// 只问目标应用自己，不点也不动焦点。问得慢就少问几处。
    static func ask(_ pid: pid_t, at words: [WindowWords.Word], known: [AXUIElement], budget: Double = 300) async -> [Hit] {
        let points = words.prefix(120).map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }, seen = Seen(refs: Set(known))
        // 自己的窗口只能在主线程问。平时不操作自己，直接跳过。
        guard pid != getpid(), !points.isEmpty else { return [] }
        let task = Task.detached(priority: .userInitiated) { () -> Box in
            let root = AXUIElementCreateApplication(pid), begun = Ledger.now
            AXUIElementSetMessagingTimeout(root, 0.15)
            var tried = seen.refs, hits = [Hit]()
            for p in points {
                if Task.isCancelled || Ledger.now - begun > budget { break }
                var found: AXUIElement?
                guard AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &found) == .success else { continue }
                // 命中的往往是按钮里的字，往外找几层。
                var at = found
                for _ in 0..<4 {
                    guard let e = at, tried.insert(e).inserted else { break }
                    if let h = look(e) {
                        hits.append(h)
                        break
                    }
                    at = child(e, kAXParentAttribute)
                }
            }
            return Box(hits: hits)
        }
        return await withTaskCancellationHandler { await task.value.hits } onCancel: { task.cancel() }
    }

    private struct Box: @unchecked Sendable { let hits: [Hit] }
    private struct Seen: @unchecked Sendable { let refs: Set<AXUIElement> }
}
