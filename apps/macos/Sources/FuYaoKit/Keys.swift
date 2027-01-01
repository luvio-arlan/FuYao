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

    /// Prepare both events before submitting either. A failure to construct
    /// the matching release must never leave the keyboard pressed.
    @MainActor private static func key(_ code: CGKeyCode, _ flags: CGEventFlags, down: Bool,
                                      text: [UniChar]? = nil) -> CGEvent? {
        let source = CGEventSource(stateID: .privateState)
        source?.userData = mine
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return nil }
        e.setIntegerValueField(.eventSourceUserData, value: mine)
        e.flags = flags
        if let text {
            text.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength:$0.count,unicodeString:$0.baseAddress) }
        }
        return e
    }

    @MainActor private static func stroke(_ code: CGKeyCode, _ flags: CGEventFlags,
                                         _ pid: pid_t, text: [UniChar]? = nil) throws -> Delivery.Stroke {
        guard let down = key(code,flags,down:true,text:text),
              let up = key(code,flags,down:false,text:text) else { throw AX.Failure.refused }
        return try Delivery.press(.key, down:{ down.postToPid(pid) }, up:{ up.postToPid(pid) })
    }

    @MainActor static func press(_ s: String, pid: pid_t) -> Bool {
        guard let k = parse(s), let press = try? stroke(k.code,k.flags,pid) else { return false }
        press.release()
        return true
    }

    @MainActor static func press(_ s: String, hold: Int?, pid: pid_t) async throws -> Bool {
        guard let k = parse(s) else { return false }
        let press = try stroke(k.code,k.flags,pid)
        defer { press.release() }
        guard let hold else { return true }
        let end = ContinuousClock.now + .milliseconds(hold)
        try await Task.sleep(for: .milliseconds(min(400, hold)))
        while ContinuousClock.now < end {
            guard let e = key(k.code,k.flags,down:true) else { throw AX.Failure.refused }
            e.setIntegerValueField(.keyboardEventAutorepeat,value:1)
            try press.more { e.postToPid(pid) }
            try await Task.sleep(until:min(end,.now + .milliseconds(60)),clock:.continuous)
        }
        return true
    }

    /// Shift-return inserts a line break. Yield and validate the exact field
    /// before each chunk, including each line break.
    @MainActor static func type(_ s: String, pid: pid_t, stillHere: () -> Bool) async throws {
        var first = true
        func check() async throws {
            if !first { await Task.yield() }
            first = false
            try Task.checkCancellation()
            if !stillHere() { throw AX.Failure.changed }
        }
        for (i, line) in s.components(separatedBy: "\n").enumerated() {
            if i > 0 {
                try await check()
                try stroke(CGKeyCode(kVK_Return),.maskShift,pid).release()
            }
            var rest = Substring(line)
            while !rest.isEmpty {
                try await check()
                let chunk = rest.prefix(12)
                rest = rest.dropFirst(chunk.count)
                try stroke(0,[],pid,text:Array(chunk.utf16)).release()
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

    /// Prepare a complete pair pinned to the same live window.
    @MainActor private static func touch(_ p: CGPoint, _ w: (id: Int, frame: CGRect),
                                         _ pid: pid_t, nth: Int = 1, right: Bool = false) throws -> Delivery.Stroke {
        guard let down = button(true,p,w,nth:nth,right:right),
              let up = button(false,p,w,nth:nth,right:right) else { throw AX.Failure.refused }
        return try Delivery.press(.click,down:{ down.postToPid(pid) },up:{ up.postToPid(pid) })
    }

    @MainActor static func click(_ p: CGPoint, pid: pid_t, right: Bool = false) -> Bool {
        guard let w = window(at:p,pid:pid), let held = try? touch(p,w,pid,right:right) else { return false }
        held.release()
        return true
    }

    @MainActor static func click(_ p: CGPoint, pid: pid_t, expecting windowID: CGWindowID? = nil,
                                 times: Int, right: Bool = false) async throws -> Bool {
        guard let w = window(at:p,pid:pid), windowID.map({ Int($0) == w.id }) ?? true else { return false }
        try touch(p,w,pid,right:right).release()
        if times == 2 {
            await Task.yield()
            try Task.checkCancellation()
            guard let again = window(at:p,pid:pid), w.id == again.id, w.frame == again.frame else { throw AX.Failure.changed }
            try touch(p,w,pid,nth:2,right:right).release()
        }
        return true
    }

    /// Only use the real cursor while both endpoints belong to this app.
    /// An interrupted drag releases at the last posted position. It must
    /// never replay a move to the start or reclaim the user's cursor.
    @MainActor static func drag(from a: CGPoint, to b: CGPoint, pid: pid_t) async throws -> Bool {
        guard let w = window(at:a,pid:pid), let target = window(at:b,pid:pid), w.id == target.id else { return false }
        let real = pid != getpid() && owner(at:a) == pid && owner(at:b) == pid
        let home = CGEvent(source:nil)?.location
        func event(_ type: CGEventType, _ p: CGPoint) throws -> CGEvent {
            guard let e = CGEvent(mouseEventSource:CGEventSource(stateID:.privateState), mouseType:type,
                                  mouseCursorPosition:p, mouseButton:.left) else { throw AX.Failure.refused }
            if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value:1) }
            e.setIntegerValueField(.eventSourceUserData,value:mine)
            if !real { aim(e,w,p) }
            return e
        }
        func send(_ e: CGEvent) {
            if real { e.post(tap:.cghidEventTap) } else { e.postToPid(pid) }
        }
        let down = try event(.leftMouseDown,a), up = try event(.leftMouseUp,a)
        if real {
            let hover = try event(.mouseMoved,a)
            try Delivery.post(.drag) { send(hover) }
        }
        let held = try Delivery.press(.drag,down:{ send(down) },up:{ send(up) })
        defer { held.release() }
        func slide(_ p: CGPoint) throws {
            guard let live = window(at:p,pid:pid), live.id == w.id, live.frame == w.frame,
                  !real || owner(at:p) == pid else { throw AX.Failure.changed }
            let e = try event(.leftMouseDragged,p)
            try held.more {
                send(e)
                up.location = p
                if !real { aim(up,w,p) }
            }
        }
        try await Task.sleep(for:.milliseconds(120))
        let n = max(12, min(36, Int(hypot(b.x - a.x, b.y - a.y) / 16)))
        for i in 1...n {
            let t = Double(i) / Double(n), s = t * t * (3 - 2 * t)
            try slide(CGPoint(x:a.x+(b.x-a.x)*s, y:a.y+(b.y-a.y)*s))
            try await Task.sleep(for:.milliseconds(14))
        }
        try slide(b)
        try await Task.sleep(for:.milliseconds(160))
        held.release()
        if real, let home, let e = try? event(.mouseMoved,home) {
            try Delivery.post(.drag) { send(e) }
        }
        return true
    }

    /// 真的光标点在这里，会是谁接走。
    private static func owner(at p: CGPoint) -> pid_t? {
        var hit: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &pid) == .success else { return nil }
        return pid
    }

    @MainActor static func click(_ p: CGPoint, hold: Int, pid: pid_t, expecting windowID: CGWindowID? = nil) async throws -> Bool {
        guard let w = window(at:p,pid:pid), windowID.map({ Int($0) == w.id }) ?? true else { return false }
        let held = try touch(p,w,pid)
        defer { held.release() }
        try await Task.sleep(for:.milliseconds(hold))
        return true
    }

    @MainActor private static func button(_ down: Bool, _ p: CGPoint, _ w: (id: Int, frame: CGRect),
                                         nth: Int, right: Bool) -> CGEvent? {
        let e: CGEvent?
        if place != nil {
            e = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: right ? (down ? .rightMouseDown : .rightMouseUp) : down ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: p, mouseButton: right ? .right : .left)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(nth))
        } else {
            // 别人的窗口，NSEvent 当成屏幕坐标换算，所以从主屏高度倒着减。
            let at = CGPoint(x: p.x - w.frame.minX, y: CGDisplayBounds(CGMainDisplayID()).height - (p.y - w.frame.minY))
            e = NSEvent.mouseEvent(with: right ? (down ? .rightMouseDown : .rightMouseUp) : down ? .leftMouseDown : .leftMouseUp, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.id, context: nil, eventNumber: nth, clickCount: nth, pressure: down ? 1 : 0)?.cgEvent
        }
        guard let e else { return nil }
        aim(e, w, p)
        return e
    }

    @MainActor private static func scroll(_ lines: Int32, across: Bool, at p: CGPoint, pid: pid_t) -> CGEvent? {
        guard place != nil, let w = window(at: p, pid: pid), let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: across ? 0 : lines, wheel2: across ? lines : 0, wheel3: 0) else { return nil }
        e.location = p
        aim(e, w, p)
        return e
    }

    @MainActor static func wheel(_ lines: Int32, across: Bool = false, at p: CGPoint, pid: pid_t) -> Bool {
        guard let e = scroll(lines,across:across,at:p,pid:pid) else { return false }
        do {
            try Delivery.post(.wheel) { e.postToPid(pid) }
            return true
        } catch { return false }
    }

    #if FUYAO_DEV
    /// Standalone cross-process test target, never used by TaskEngine.
    @MainActor public static func probe(_ p: CGPoint, pid: pid_t) -> Bool {
        guard let e = scroll(-3,across:false,at:p,pid:pid) else { return false }
        e.postToPid(pid)
        return true
    }
    #endif
}
