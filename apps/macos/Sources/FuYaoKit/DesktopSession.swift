import AppKit

/// A negative signal only. AX permissions and window/field identity are
/// checked separately for each operation, even if this Mac appears unlocked.
enum DesktopSession {
    static var unavailable: Bool {
        interrupted(CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    static func interrupted(_ session: [String: Any]?) -> Bool {
        guard let session else { return true }
        // CGSession.h documents console membership and login completion.
        // ScreenIsLocked is an optional supplementary hint on macOS.
        return session[kCGSessionOnConsoleKey as String] as? Bool == false ||
            session[kCGSessionLoginDoneKey as String] as? Bool == false ||
            session["CGSSessionScreenIsLocked"] as? Bool == true
    }
}

extension TaskEngine {
    /// Nothing resumes automatically. A new summon binds a fresh window.
    public func suspendDesktop() {
        deliveryGate.freeze()
        // macOS can report lock, screen sleep and session deactivation in
        // succession. Preserve a real interruption until the next request.
        let active = walk != nil || busy || micActive || speaking || !numbers.isEmpty || consent != nil || confirmation != nil || question != nil
        let previous = notice
        // 锁屏时一定关掉麦克风。回来以后再接着待命，不接着听。
        muteMic()
        stop()
        models.runner?.reset()
        // A new desktop session requires a new observation and fresh
        // one-time sharing consent, even for the same document and model.
        talking = false
        conversationFiles.removeAll()
        _ = try? brain.call("clear")
        reading = nil
        actuator.workingApp = nil
        actuator.frames.removeAll()
        actuator.rest = nil
        seenShot = nil
        onScreen = []
        nextImage = nil
        lastForm = nil
        notice = active
            ? Notice(kind: .attention, text: L("桌面会话已中断。请重新下达指令。", "Desktop session interrupted. Give a new instruction to continue."))
            : previous
    }
}
