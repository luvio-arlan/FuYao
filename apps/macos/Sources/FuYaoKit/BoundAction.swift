import AppKit

extension Actuator {
    /// Bind once, before asking for permission. A reused e1 identifier, a new
    /// first responder or a button renamed during the glide cannot retarget it.
    @MainActor
    struct Binding {
        let window: Window
        let requested: Target
        private(set) var source: SceneAnchor
        var appKey: String { window.app.bundleIdentifier ?? "instance.\(window.identity.instance)" }
        var form: FormFence?
        let element: AXUIElement?
        let pinnedFocus: Bool
        let identity: [String]
        let initialValue: String?
        let insertion: CFRange?
        private var path: ControlPath?
        private var requiredFrame: CGRect?
        private var requiredFragment: CGRect?
        private(set) var indexedRow = false

        init?(_ app: NSRunningApplication, target: Target, verb: String, ref: AXUIElement?) {
            let at = UInt64(Ledger.now)
            guard let window = Window(app), let focus = LiveScene.Focus(AX.app(window.pid)) else { return nil }
            self.window = window
            self.requested = target
            source = SceneAnchor(sample: LiveScene.capture(window.identity, focus: focus, at: at),
                                 objectId: UUID().uuidString)
            let pin = verb == "press_key" || (verb == "type" && target.kind != "element")
            pinnedFocus = pin
            let element = pin ? focus.element : ref
            self.element = element
            guard let element else {
                if target.kind == "element" || verb == "type" || verb == "click" && target.kind != "point" { return nil }
                identity = []
                initialValue = nil
                insertion = nil
                return
            }
            guard window.contains(element) else { return nil }
            identity = ControlStamp.describe(element)
            guard !identity.isEmpty else { return nil }
            if verb == "type", !AX.protected(element) {
                initialValue = AX.attr(element, kAXValueAttribute)
                insertion = pin ? AX.selection(element) : nil
            } else {
                initialValue = nil
                insertion = nil
            }
        }

        var context: String { identity.filter { !$0.isEmpty }.map { String($0.prefix(160)) }.joined(separator: " ") }

        /// Between observing the UI and receiving a response, a browser may
        /// reuse the same button or the user may update the form. Compare with
        /// the model's observation *before* classifying or asking for approval.
        mutating func matches(_ shot: Scan.Shot, raw: Int?, typing: Bool) -> Bool {
            guard window.matches(shot), let sample = shot.sample, adopt(sample) else { return false }
            let index = raw ?? (pinnedFocus ? shot.elements.firstIndex(where: { $0.focused }) : nil)
            guard let index else { return !typing && raw == nil }
            guard let element, shot.refs.indices.contains(index), shot.elements.indices.contains(index),
                  CFEqual(element, shot.refs[index]), let stamp = shot.stamps[index],
                  stamp.agrees(with: identity, initial: initialValue, typing: typing) else { return false }
            let observed = shot.elements[index]
            guard observed.enabled, observed.shown, !observed.secret else { return false }
            if !pinnedFocus, shot.frames.indices.contains(index), shot.frames[index].isUsable {
                guard AX.frame(element) == shot.frames[index] else { return false }
                requiredFrame = shot.frames[index]
                requiredFragment = shot.displayFrame(index)
            }
            guard let observed = ControlPath(shot: shot, raw: index), observed.current() else { return false }
            path = observed
            indexedRow = shot.indexedRows[index] != nil
            return true
        }

        mutating func adopt(_ sample: SceneSample) -> Bool {
            guard sample.valid, sample.instance == window.identity.instance,
                  sample.windowId == window.identity.localKey else { return false }
            source = SceneAnchor(sample: sample, objectId: source.objectId)
            return true
        }

        /// A fresh check never refreshes the model's original timestamp. If we
        /// read a changed field back or undo it, the old value no longer applies.
        func sample(allowValueChange: Bool = false, since start: UInt64? = nil) -> SceneAnchor? {
            let at = start ?? UInt64(Ledger.now)
            guard !DesktopSession.unavailable, !Task.isCancelled else { return nil }
            let app = AX.app(window.pid)
            guard let focus = LiveScene.Focus(app) else { LiveScene.invalidate(); return nil }
            let proof = LiveScene.capture(window.identity, focus: focus, at: at)
            guard allowValueChange ? sameControl() : current(),
                  LiveScene.Focus(app) == focus, LiveScene.current(proof) else { return nil }
            return SceneAnchor(sample: proof, objectId: source.objectId)
        }

        /// The published name can be derived from a separate caption or a
        /// row. The binding has already rechecked its AX identity and path.
        func node(for target: Target) -> [String:Any]? {
            guard target.kind == "element", let ref = target.ref, let role = ControlStamp.role(of: identity) else { return nil }
            let box = requiredFrame ?? (element.flatMap(AX.frame) ?? .zero)
            func coordinate(_ v: CGFloat) -> Int {
                v.isFinite ? Int(min(CGFloat(Int32.max), max(CGFloat(Int32.min), v.rounded()))) : 0
            }
            return ["id": ref, "role": role, "label": target.label ?? "", "enabled": true,
                    "actions": [String](), "depth": 0,
                    "bounds": ["x":coordinate(box.origin.x),"y":coordinate(box.origin.y),
                               "w":coordinate(box.width),"h":coordinate(box.height)]]
        }

        /// A later readback may have a new value or focus. Its owner and
        /// identity must still match, even when the app recycles a control.
        func sameControl() -> Bool {
            guard window.current() else { return false }
            guard let element else { return true }
            return window.contains(element) && !identity.isEmpty && identity == ControlStamp.describe(element)
                && path?.current() != false
        }

        var originalGeometry: Bool {
            guard let element, let requiredFrame, let requiredFragment else { return false }
            return AX.frame(element) == requiredFrame && displayFrame == requiredFragment
        }

        var displayFrame: CGRect? {
            guard let element, let bounds = AX.frame(window.window) else { return nil }
            if let path { return path.visibleFrame(in: bounds) }
            guard let full = AX.frame(element), Scan.visible(full, inside: bounds) else { return nil }
            return full.intersection(bounds)
        }

        /// Only a physical mouse fallback needs this. The element can still
        /// exist with its original name and rectangle under a new overlay.
        /// Ask the target application which control would receive this exact
        /// event. Accept only the target or its noninteractive caption.
        func mousePoint() -> CGPoint? {
            guard let visible = displayFrame, visible.isUsable,
                  requiredFragment == nil || requiredFragment == visible,
                  !DesktopSession.unavailable, !Task.isCancelled else { return nil }
            // 一行的正中间可能正好是另一个小按钮，往两边各找一处。
            for x in [0.5, 0.3, 0.7, 0.12] {
                let p = CGPoint(x: visible.minX + visible.width * x, y: visible.midY)
                var hit: AXUIElement?
                let result = AXUIElementCopyElementAtPosition(AX.app(window.pid), Float(p.x), Float(p.y), &hit)
                if result == .success, let hit, acceptsMouseHit(hit) { return p }
                #if DEBUG || FUYAO_DEV
                // 系统不支持在同一个进程里这样问。练习窗口改问自己：这一点最上面的是不是它。
                if result == .notImplemented, AX.rehearsing, window.pid == getpid(), onTop(at: p) { return p }
                #endif
                // 按钮和输入框只认正中间，偏了就说明上面盖着东西。
                guard x != 0.5 || visible.width > 120 && Self.wide.contains(identity.first ?? "") else { return nil }
            }
            return nil
        }

        #if DEBUG || FUYAO_DEV
        private func onTop(at p: CGPoint) -> Bool {
            let at = CGPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
            let here = NSApp.windows.filter { $0.isVisible && $0.frame.contains(at) }
            guard let w = here.first(where: { AX.attr(window.window, kAXTitleAttribute) as String? == $0.title }), let root = w.contentView,
                  w.attachedSheet == nil, !(w.childWindows ?? []).contains(where: here.contains) else { return false }
            return root.hitTest(w.convertPoint(fromScreen: at))?.accessibilityLabel() == identity.dropFirst(3).first
        }
        #endif

        /// 占一整行的东西。
        static let wide: Set<String> = ["AXRow", "AXCell", "AXGroup", "AXStaticText"]
        /// 不会自己接走点击的壳。表格的一行，鼠标先碰到的是单元格。
        static let shells: Set<String> = ["AXStaticText", "AXImage", "AXHeading", "AXGroup", "AXCell", "AXUnknown"]

        /// When the provider exposes a button's label as the deepest hit,
        /// check that no other actionable control lies between the two.
        func acceptsMouseHit(_ hit: AXUIElement) -> Bool {
            guard let element else { return false }
            return Self.leads(from: hit, to: element) || holds(hit, element)
        }

        /// 有的应用只答到一行或一格，里面的字要自己认领。盖在上面的东西不会是它的上级。
        private func holds(_ hit: AXUIElement, _ element: AXUIElement) -> Bool {
            guard Self.shells.contains(identity.first ?? ""), !Scan.actions(element).contains(kAXPressAction),
                  ["AXRow", "AXCell", "AXGroup"].contains(AX.attr(hit, kAXRoleAttribute) as String? ?? "") else { return false }
            var up = AX.element(element, kAXParentAttribute)
            for _ in 0..<4 {
                guard let item = up else { return false }
                if CFEqual(item, hit) { return true }
                up = AX.element(item, kAXParentAttribute)
            }
            return false
        }

        static func leads(from hit: AXUIElement, to element: AXUIElement) -> Bool {
            var current: AXUIElement? = hit
            for _ in 0..<8 {
                guard let item = current else { return false }
                if CFEqual(item, element) { return true }
                guard let role: String = AX.attr(item, kAXRoleAttribute),
                      shells.contains(role),
                      !Scan.actions(item).contains(kAXPressAction) else { return false }
                current = AX.element(item, kAXParentAttribute)
            }
            return false
        }

        func current() -> Bool {
            guard sameControl() else { return false }
            if pinnedFocus {
                let now = AX.focused(window.pid)
                if let element {
                    guard let now, CFEqual(now, element) else { return false }
                } else if now != nil { return false }
            }
            guard let element else { return true }
            if let form, !form.ready(element) { return false }
            if let requiredFrame, AX.frame(element) != requiredFrame { return false }
            if let initialValue, (AX.attr(element, kAXValueAttribute) as String?)?.utf8.elementsEqual(initialValue.utf8) != true { return false }
            if let insertion {
                guard let range = AX.selection(element), range.location == insertion.location, range.length == insertion.length else { return false }
            }
            return true
        }
    }

    static let semanticVerbs: Set<String> = ["click","type","scroll","invoke_menu","press_key"]

    /// Classify a key by the live field, not a model-provided description of the field.
    func prepare(_ id: String, target: Target, verb: String, params: [String:String], observed: Binding? = nil, source: SceneSample? = nil) -> [String:String] {
        if verb == "undo", let observed {
            bindings[id] = observed
            return params
        }
        guard Self.semanticVerbs.contains(verb) || verb == "arrange_window", let app = workingApp else { return params }
        // An element has exactly one provenance. Never resolve a stale ID
        // through a shared table after the original snapshot was discarded.
        guard var binding = observed ?? Binding(app, target: target, verb: verb, ref: nil),
              binding.window.app == app else { return params }
        if let source, !binding.adopt(source) { return params }
        bindings[id] = binding
        var details = params
        if verb == "press_key" { details["into"] = binding.context }
        if verb == "click" { details["control"] = binding.context }
        return details
    }
}

extension AX {
    static func selection(_ e: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return range
    }
}
