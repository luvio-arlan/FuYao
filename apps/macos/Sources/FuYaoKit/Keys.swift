import AppKit
import Carbon.HIToolbox

/// 键盘事件只投给目标应用：不碰用户的鼠标，也不影响用户正在别处打的字。
public enum Keys {
    /// 写在事件上的记号，用来把自己发的按键和用户按的区分开。
    static let mine: Int64 = 0x4655_5941

    private static let named: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape, "esc": kVK_Escape,
        "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
        "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
        "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal,
    ]

    /// `cmd+shift+n` → 键码与修饰键。不认识的返回 nil，不猜。
    static func parse(_ s: String) -> (code: CGKeyCode, flags: CGEventFlags)? {
        var parts = s.lowercased().split(separator: "+", omittingEmptySubsequences: true).map(String.init)
        guard let last = parts.popLast(), let code = named[last] else { return nil }
        var flags: CGEventFlags = []
        for p in parts {
            switch p {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: return nil
            }
        }
        return (CGKeyCode(code), flags)
    }

    @MainActor private static func post(_ code: CGKeyCode, _ flags: CGEventFlags, _ pid: pid_t, text: [UniChar]? = nil) {
        let src = CGEventSource(stateID: .privateState)
        src?.userData = mine
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            if let text { text.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) } }
            DeliveryTrace.post("key", release: !down)
            e.postToPid(pid)
        }
    }

    @MainActor static func press(_ s: String, pid: pid_t) -> Bool {
        guard let k = parse(s) else { return false }
        post(k.code, k.flags, pid)
        return true
    }

    /// 按住一段时间再松开。中途叫停也一定松手，不会把键卡在按下的状态。
    @MainActor static func press(_ s: String, hold: Int?, pid: pid_t) async throws -> Bool {
        guard let hold else { return press(s, pid: pid) }
        guard let k = parse(s) else { return false }
        let src = CGEventSource(stateID: .privateState)
        src?.userData = mine
        func send(_ down: Bool, again: Bool = false) {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: k.code, keyDown: down) else { return }
            e.flags = k.flags
            e.setIntegerValueField(.keyboardEventAutorepeat, value: again ? 1 : 0)
            DeliveryTrace.post("key", release: !down)
            e.postToPid(pid)
        }
        send(true)
        defer { send(false) }
        let end = ContinuousClock.now + .milliseconds(hold)
        try await Task.sleep(for: .milliseconds(min(400, hold)))
        // 和真键盘一样，按住的时候会一直重复。
        while ContinuousClock.now < end {
            send(true, again: true)
            try await Task.sleep(for: .milliseconds(60))
        }
        return true
    }

    /// 逐段打字。换行用 ⇧回车，聊天框里也只是换行，不会把没写完的话发出去。
    @MainActor static func type(_ s: String, pid: pid_t, stillHere: () -> Bool) async throws {
        var chunks = 0
        func check() async throws {
            if chunks > 0, chunks.isMultiple(of: 4) { await Task.yield() }
            try Task.checkCancellation()
            if chunks.isMultiple(of: 4), !stillHere() { throw AX.Failure.changed }
            chunks += 1
        }
        for (i, line) in s.components(separatedBy: "\n").enumerated() {
            if i > 0 { try await check(); post(CGKeyCode(kVK_Return), .maskShift, pid) }
            var rest = Substring(line)
            while !rest.isEmpty {
                try await check()
                let chunk = rest.prefix(12)
                rest = rest.dropFirst(chunk.count)
                post(0, [], pid, text: Array(String(chunk).utf16))
            }
        }
    }

    /// 这个点落在该应用的哪个窗口上，从前往后找。只读窗口位置，不读内容。
    private static func window(at p: CGPoint, pid: pid_t) -> (id: Int, frame: CGRect)? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // 自己盖在上面、不接鼠标的指针层不算。
        let glass = pid == ProcessInfo.processInfo.processIdentifier ? MainActor.assumeIsolated { Set(NSApp.windows.filter(\.ignoresMouseEvents).map(\.windowNumber)) } : []
        for w in list where w[kCGWindowOwnerPID as String] as? pid_t == pid {
            guard let id = w[kCGWindowNumber as String] as? Int, !glass.contains(id), let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }), b.contains(p) else { continue }
            return (id, b)
        }
        return nil
    }

    /// 事件在窗口里的位置，左上角为原点。系统没有公开的写法，找不到这个函数就走各自的退路。
    private static let place: (@convention(c) (CGEvent, CGPoint) -> Void)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self) }

    /// 写明落在哪个窗口的哪个位置。不写的话，应用收到了也不知道该交给谁，这一下就白点了。
    private static func aim(_ e: CGEvent, _ w: (id: Int, frame: CGRect), _ p: CGPoint) {
        e.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(w.id)) // NSEvent 从这一格读窗口号
        e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(w.id))
        e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(w.id))
        e.setIntegerValueField(.eventSourceUserData, value: mine)
        place?(e, CGPoint(x: p.x - w.frame.minX, y: p.y - w.frame.minY))
    }

    /// 控件不支持「按下」时的退路：把点击投给应用自己，屏幕上的光标不动。
    @MainActor static func click(_ p: CGPoint, pid: pid_t, expecting windowID: CGWindowID? = nil, times: Int = 1, right: Bool = false) -> Bool {
        guard let w = window(at: p, pid: pid), windowID.map({ Int($0) == w.id }) ?? true else { return false }
        return (1...max(1, min(2, times))).allSatisfy { touch(true, p, w, pid, nth: $0, right: right) && touch(false, p, w, pid, nth: $0, right: right) }
    }

    /// 从一处拖到另一处。拖文件、拖滑块时，系统跟的是真的光标，所以借用一下，放下就还回原处。
    /// 两头有一头被别的窗口盖着，就不碰光标，只把拖动交给应用自己。中途叫停，回到起点再松手，什么都不会落下。
    @MainActor static func drag(from a: CGPoint, to b: CGPoint, pid: pid_t) async throws -> Bool {
        guard let w = await MainActor.run(body: { window(at: b, pid: pid) == nil ? nil : window(at: a, pid: pid) }) else { return false }
        let real = pid != ProcessInfo.processInfo.processIdentifier && owner(at: a) == pid && owner(at: b) == pid
        let home = CGEvent(source: nil)?.location
        func send(_ type: CGEventType, _ p: CGPoint) -> Bool {
            guard let e = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return false }
            if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: 1) }
            e.setIntegerValueField(.eventSourceUserData, value: mine)
            DeliveryTrace.post("drag", release: type == .leftMouseUp)
            if real { e.post(tap: .cghidEventTap) } else { aim(e, w, p); e.postToPid(pid) }
            return true
        }
        defer { if real, let home { _ = send(.mouseMoved, home) } }
        if real { _ = send(.mouseMoved, a) }
        guard send(.leftMouseDown, a) else { return false }
        var at = a
        do {
            // 按稳了再动：有的应用要停一下才认是拖动。
            try await Task.sleep(for: .milliseconds(120))
            let n = max(12, min(36, Int(hypot(b.x - a.x, b.y - a.y) / 16)))
            for i in 1...n {
                let t = Double(i) / Double(n), s = t * t * (3 - 2 * t)
                at = CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s)
                _ = send(.leftMouseDragged, at)
                try await Task.sleep(for: .milliseconds(14))
            }
            // 落点要亮起来才接得住。
            _ = send(.leftMouseDragged, b)
            try await Task.sleep(for: .milliseconds(160))
        } catch {
            _ = send(.leftMouseDragged, a)
            _ = send(.leftMouseUp, a)
            throw error
        }
        return send(.leftMouseUp, b)
    }

    /// 真的光标点在这里，会是谁接走。
    private static func owner(at p: CGPoint) -> pid_t? {
        var hit: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &pid) == .success else { return nil }
        return pid
    }

    /// 按住一段时间再松开。
    @MainActor static func click(_ p: CGPoint, hold: Int, pid: pid_t) async throws -> Bool {
        guard let w = await MainActor.run(body: { window(at: p, pid: pid) }), touch(true, p, w, pid) else { return false }
        defer { _ = touch(false, p, w, pid) }
        try await Task.sleep(for: .milliseconds(hold))
        return true
    }

    @MainActor private static func touch(_ down: Bool, _ p: CGPoint, _ w: (id: Int, frame: CGRect), _ pid: pid_t, nth: Int = 1, right: Bool = false) -> Bool {
        let e: CGEvent?
        if place != nil {
            e = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: right ? (down ? .rightMouseDown : .rightMouseUp) : down ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: p, mouseButton: right ? .right : .left)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(nth))
        } else {
            // 别人的窗口，NSEvent 当成屏幕坐标换算，所以从主屏高度倒着减。
            let at = CGPoint(x: p.x - w.frame.minX, y: CGDisplayBounds(CGMainDisplayID()).height - (p.y - w.frame.minY))
            e = NSEvent.mouseEvent(with: right ? (down ? .rightMouseDown : .rightMouseUp) : down ? .leftMouseDown : .leftMouseUp, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.id, context: nil, eventNumber: nth, clickCount: nth, pressure: down ? 1 : 0)?.cgEvent
        }
        guard let e else { return false }
        aim(e, w, p)
        DeliveryTrace.post("click", release: !down)
        e.postToPid(pid)
        return true
    }

    @MainActor static func wheel(_ lines: Int32, across: Bool = false, at p: CGPoint, pid: pid_t) -> Bool {
        guard place != nil, let w = window(at: p, pid: pid), let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: across ? 0 : lines, wheel2: across ? lines : 0, wheel3: 0) else { return false }
        e.location = p
        aim(e, w, p)
        DeliveryTrace.post("wheel")
        e.postToPid(pid)
        return true
    }

    #if FUYAO_DEV
    /// 开发构建专用：跨进程核对滚轮落在哪里。
    @MainActor public static func probe(_ p: CGPoint, pid: pid_t) -> Bool { wheel(-3, at: p, pid: pid) }
    #endif
}
