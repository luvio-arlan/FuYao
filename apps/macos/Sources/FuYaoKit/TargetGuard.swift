import AppKit

/// A proof is local to a live process. UI references are deliberately never serialized.
extension Actuator {
    @MainActor
    struct Window {
        let app: NSRunningApplication
        let window: AXUIElement
        let identity: WindowIdentity
        var title: String { identity.title }
        let pid: pid_t

        init?(_ app: NSRunningApplication) {
            let pid = app.processIdentifier
            guard !app.isTerminated, AX.may(app.bundleIdentifier), let w = AX.window(pid) else { return nil }
            self.pid = pid
            self.app = app
            window = w
            guard let stamp = WindowIdentity.read(pid, w) else { return nil }
            identity = stamp
        }

        func current() -> Bool {
            guard !app.isTerminated, AX.may(app.bundleIdentifier),
                  let w = AX.window(pid), CFEqual(w, window) else { return false }
            return WindowIdentity.read(pid, w) == identity
        }

        func matches(_ shot: Scan.Shot) -> Bool {
            guard let other = shot.windowRef, CFEqual(window, other) else { return false }
            return shot.matches(identity)
        }

        /// The cloud of words can stay unchanged under a floating window.
        /// Ask the system which active window would receive this exact point.
        func receivesVisualTap(_ p: CGPoint) -> Bool {
            guard app.isActive, Float(p.x).isFinite, Float(p.y).isFinite else { return false }
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
                  let first = hit, CFEqual(first, window) || contains(first) else { return false }
            for _ in 0..<16 {
                guard let e = hit, let role: String = AX.attr(e, kAXRoleAttribute),
                      !AX.protected(e) else { return false }
                let subrole: String = AX.attr(e, kAXSubroleAttribute) ?? ""
                if CFEqual(e, window) {
                    return role == "AXWindow" && ["", "AXUnknown", "AXStandardWindow"].contains(subrole)
                        && app.isActive && !DesktopSession.unavailable && WindowCapture.allowed
                }
                var names: CFArray?
                guard AXUIElementCopyActionNames(e, &names) == .success, let actions = names as? [String],
                      VisualWord.passive(role, subrole: subrole, actions: actions) else { return false }
                hit = AX.element(e, kAXParentAttribute)
            }
            return false
        }

        func contains(_ e: AXUIElement) -> Bool {
            var owner: pid_t = 0
            guard AXUIElementGetPid(e, &owner) == .success, owner == pid,
                  AX.attr(e, kAXRoleAttribute) as String? != nil,
                  AX.attr(e, kAXEnabledAttribute) as Bool? != false else { return false }
            if let parent = AX.element(e, kAXWindowAttribute) { return CFEqual(parent, window) }
            // A detached menu is owned by its app, not the document window.
            if AX.attr(e, kAXRoleAttribute) as String? == "AXMenuItem" { return true }
            // 自绘应用的控件常常不说自己在哪个窗口，沿着上级找。
            var up = AX.element(e, kAXParentAttribute)
            for _ in 0..<16 {
                guard let item = up else { return false }
                if CFEqual(item, window) { return true }
                up = AX.element(item, kAXParentAttribute)
            }
            return false
        }
    }

    /// Keep the recipient, draft and destination observed when we displayed a confirmation.
    /// A human edit or a changed document invalidates the old answer.
    @MainActor
    struct Approval {
        let anchor: Window?
        var fields: [(AXUIElement, String)] = []
        var summary: [String]

        init(_ app: NSRunningApplication) {
            anchor = Window(app)
            summary = [app.localizedName, anchor?.title].compactMap { $0 }.filter { !$0.isEmpty }
            guard let anchor else { return }
            func include(_ e: AXUIElement) {
                guard !fields.contains(where: { CFEqual($0.0, e) }),
                      let role: String = AX.attr(e, kAXRoleAttribute), Scan.editable.contains(role),
                      !AX.protected(e), let value: String = AX.attr(e, kAXValueAttribute) else { return }
                fields.append((e, value))
                if !value.isEmpty {
                    let name: String = AX.attr(e, kAXTitleAttribute) ?? AX.attr(e, kAXDescriptionAttribute) ?? ""
                    summary.append((name.isEmpty ? "" : name + "  ") + String(value.prefix(160)) + (value.count > 160 ? "…" : ""))
                }
            }
            if let f = AX.focused(anchor.pid) { include(f) }
            AX.walk(anchor.window, budget: 0.09) { e in
                include(e)
                return fields.count < 24
            }
        }

        func matches() -> Bool {
            guard let anchor, anchor.current() else { return false }
            return fields.allSatisfy { e, value in
                anchor.contains(e) && !AX.protected(e)
                    && (AX.attr(e, kAXValueAttribute) as String?)?.utf8.elementsEqual(value.utf8) == true
            }
        }
    }

    /// Comparison uses the UTF-16 selection range returned by AppKit, including emoji and CJK.
    static func inserted(_ string: String, into old: String, at e: AXUIElement) -> String? {
        var raw: CFTypeRef?, range = CFRange()
        guard AXUIElementCopyAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
              AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0,
              range.length >= 0, range.location <= old.utf16.count, range.length <= old.utf16.count - range.location,
              let r = Range(NSRange(location: range.location, length: range.length), in: old) else { return nil }
        return old.replacingCharacters(in: r, with: string)
    }
}

extension AX {
    nonisolated static func sensitiveName(_ s: String) -> Bool {
        let name = s.lowercased().filter { !$0.isWhitespace && !"-_".contains($0) }
        return ["密码", "口令", "验证码", "校验码", "动态码", "支付码", "银行卡号", "信用卡号", "安全码", "密钥",
                "password", "passcode", "onetimecode", "verificationcode", "securitycode", "cardnumber", "ccnumber", "apikey", "cvv"]
            .contains(where: name.contains) || ["otp", "pin", "cvc"].contains(name)
    }

    static func protected(_ e: AXUIElement) -> Bool {
        if attr(e, kAXSubroleAttribute) as String? == "AXSecureTextField" { return true }
        return [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute, "AXDOMIdentifier"]
            .contains { name in (attr(e, name) as String?).map(sensitiveName) ?? false }
    }
}
