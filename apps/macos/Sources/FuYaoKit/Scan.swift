import AppKit
import ApplicationServices

/// 看屏。一次把整个窗口的控件树读下来，批量取属性，在后台线程跑，界面不卡。
public enum Scan {
    typealias Raw = SceneNode

    struct Shot: @unchecked Sendable {
        var app = "", window = "", windowKey = ""
        var pid: pid_t = 0
        var windowRef: AXUIElement?
        var identity: WindowIdentity?
        var sample: SceneSample?
        var stale = false
        var elements: [Raw] = []
        var refs: [AXUIElement] = []
        var frames: [CGRect] = []
        // Keep full bounds for identity checks and the visible fragment for
        // guidance, numbered badges and pointer motion. Usually they coincide.
        var fragments: [Int: CGRect] = [:]
        func displayFrame(_ raw: Int) -> CGRect {
            fragments[raw] ?? (frames.indices.contains(raw) ? frames[raw] : .null)
        }
        var stamps: [Int: ControlStamp] = [:]
        var captions: [Int: [Int]] = [:]
        var linkedLabels: [Int: Int] = [:]
        // Unnamed native rows often contain several AXTextField cells. Their
        // values are never labels. Keep the framework's absolute index locally.
        var indexedRows: [Int: Int] = [:]
        var partial = false
        var ms = 0.0

        func matches(_ other: WindowIdentity) -> Bool {
            !stale && pid == other.pid && window == other.title && windowKey == other.localKey && identity == other
        }

        /// 看得见的窗口里，除了红绿灯几乎没有能点、有名字的控件。
        var isPoor: Bool {
            guard !partial, frames.count == elements.count, let window = frames.first, window.isUsable else { return false }
            var named = 0
            for (i, e) in elements.enumerated() where i > 0 && e.shown && (e.press || e.edit) && !(e.label.isEmpty && e.value.isEmpty) {
                // 标题栏里的按钮不算内容。
                if frames[i].midY - window.minY > 40 { named += 1 }
                if named >= 8 { return false }
            }
            return true
        }

        /// 控件有，可有几个说不出是什么：没名字的输入框，一排没名字的图标。光看文字分不清，要连画面一起看。
        var hasGaps: Bool {
            guard !partial, frames.count == elements.count, let window = frames.first, window.isUsable else { return false }
            var blank = 0
            for (i, e) in elements.enumerated() where i > 0 && e.shown && e.enabled && !e.secret && e.label.isEmpty && frames[i].midY - window.minY > 40 {
                if e.edit { return true }
                if e.press, e.value.isEmpty, e.ident.isEmpty || e.ident.hasPrefix("_NS"), captions[i] == nil { blank += 1 }
                if blank >= 4 { return true }
            }
            return false
        }

        var mayBeWaking: Bool {
            guard !partial, elements.count < 24 else { return false }
            // NSWindow may already expose its traffic-light buttons and title.
            return !elements.contains { item in
                item.role == "AXWebArea" || item.edit || (item.press && item.parent != 0)
            }
        }
    }

    private static let attributeNames: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute,
        kAXIdentifierAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXPlaceholderValueAttribute,
        kAXChildrenAttribute, kAXVisibleRowsAttribute, kAXTitleUIElementAttribute, kAXIndexAttribute,
    ]

    /// AX gives a semantic subrole to search fields, switches and tabs. Use
    /// exactly the same representation when indexing and when following it.
    static func role(_ base: String, subrole: String) -> String {
        switch subrole {
        case "AXSearchField", "AXSwitch", "AXToggle", "AXDialog", "AXOutlineRow": subrole
        case "AXTabButton": "AXTab"
        case "AXSystemDialog": "AXDialog"
        default: base
        }
    }

    private static let contextRoles: Set<String> = [
        "AXGroup", "AXTable", "AXList", "AXSheet", "AXDialog", "AXRow", "AXOutlineRow", "AXStaticText", "AXHeading"
    ]
    private static let pressable: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXSwitch", "AXToggle", "AXRadioButton", "AXTab", "AXMenuItem",
        "AXDisclosureTriangle", "AXRow", "AXOutlineRow", "AXIncrementor",
    ]
    static let editable: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// 可能能点、也可能只是摆设的，要多问一句它支持什么动作。
    private static let maybe: Set<String> = ["AXGroup", "AXImage", "AXCell", "AXStaticText", "AXUnknown"]

    static func capture(_ pid: pid_t, limit: Int = 5000, budget: TimeInterval = 1.2) async -> Shot {
        // AX may call NSAccessibility directly for this process. Swift 6 enforces
        // MainActor on AppKit overrides even when entered via Objective-C.
        if pid == getpid() { return await MainActor.run { read(pid, limit, budget) } }
        let task = Task.detached(priority: .userInitiated) { read(pid, limit, budget) }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// WebKit starts exposing its document asynchronously on first AX access.
    /// Keep normal windows on a single pass. A nearly empty shell gets a bounded
    /// chance to populate without a second command or a fixed delay per scan.
    static func ready(_ pid: pid_t, limit: Int = 5000, budget: TimeInterval = 1.2) async throws -> Shot {
        let start = Ledger.now
        var shot = await capture(pid, limit: limit, budget: budget)
        guard !shot.stale else { throw AX.Failure.changed }
        for delay in [24, 56, 112] {
            try Task.checkCancellation()
            let timeLeft = budget - (Ledger.now - start + Double(delay)) / 1000
            guard shot.mayBeWaking, timeLeft > 0.04 else { break }
            try await Task.sleep(for: .milliseconds(delay))
            let next = await capture(pid, limit: limit, budget: timeLeft)
            guard !next.stale else { throw AX.Failure.changed }
            if let w = shot.windowRef {
                guard let new = next.windowRef, CFEqual(new, w), next.windowKey == shot.windowKey else {
                    throw AX.Failure.changed
                }
            }
            shot = next
        }
        try Task.checkCancellation()
        shot.ms = Ledger.now - start
        return shot
    }

    private static func read(_ pid: pid_t, _ limit: Int, _ budget: TimeInterval) -> Shot {
        let begun = Ledger.now
        var shot = Shot()
        let names = attributeNames as CFArray
        guard !DesktopSession.unavailable else { shot.partial = true; return shot }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.5)
        shot.app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        guard let window = focusedWindow(root) else { LiveScene.invalidate(); return shot }
        shot.pid = pid
        shot.windowRef = window
        guard let identity = WindowIdentity.read(pid, window), let focus = LiveScene.Focus(root) else {
            LiveScene.invalidate()
            return Shot(stale: true, partial: true)
        }
        let sample = LiveScene.capture(identity, focus: focus, at: UInt64(begun))
        shot.sample = sample
        shot.identity = identity
        shot.window = identity.title
        shot.windowKey = identity.localKey
        let bounds = AXGeometry.frame(window) ?? .infinite

        // AppKit can expose the entire document as the table frame, far
        // beyond the scroll view. Carry its clip through every descendant.
        var queue: [(AXUIElement, Int?, CGRect)] = [(window, nil, bounds)]
        // 弹出的菜单不在窗口里，单独挂着；开着的时候它才是用户眼前的东西。
        if let menu = openMenu(focus.element) { queue.append((menu, nil, bounds)) }
        var seen = Set(queue.map(\.0))
        seen.insert(root)
        var i = 0
        while i < queue.count {
            if Task.isCancelled || shot.elements.count >= limit || Ledger.now - begun > budget * 1000 { shot.partial = true; break }
            let (e, parent, visible) = queue[i]
            i += 1
            var out: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, names, [], &out) == .success,
                  let v = out as? [AnyObject], v.count == Self.attributeNames.count else {
                shot.partial = true
                continue
            }
            func text(_ k: Int) -> String { (v[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            var r = Raw()
            let role = text(0), sub = text(1)
            r.role = Self.role(role, subrole: sub)
            r.secret = sub == "AXSecureTextField" || role == "AXSecureTextField"
            r.edit = editable.contains(r.role)
            r.label = [text(2), text(3)].first { !$0.isEmpty } ?? (r.edit ? text(11) : "")

            var linkedCaption: Int?
            if r.edit, CFGetTypeID(v[14]) == AXUIElementGetTypeID() {
                let linked = v[14] as! AXUIElement
                let caption = string(linked, kAXValueAttribute)
                if !caption.isEmpty, r.label.isEmpty || r.label == text(11) {
                    linkedCaption = caption.hashValue
                    r.label = String(caption.prefix(120))
                }
            }
            if r.label.isEmpty, !r.edit { r.label = text(5) }
            r.ident = text(6)
            if r.edit, r.ident.isEmpty { r.ident = webName(e) }
            r.secret = r.secret || (parent.map { shot.elements[$0].secret } ?? false) || (r.edit && [r.label, text(2), text(3), text(11), r.ident].contains(where: AX.sensitiveName))
            if !r.secret { r.value = value(v[4]) }
            else { r.ident = ""; r.label = "" }
            r.enabled = (v[7] as? Bool) ?? true
            r.focused = (v[8] as? Bool) ?? false
            var frame = CGRect.null
            if let p = AXGeometry.point(v[9]), let s = AXGeometry.size(v[10]) { frame = CGRect(origin: p, size: s) }
            r.shown = !visible.isEmpty && (frame.isNull || Self.visible(frame, inside: visible))
            r.press = pressable.contains(r.role)
            if !r.press, maybe.contains(r.role), r.shown { r.press = actions(e).contains(kAXPressAction) }
            r.parent = parent
            let at = shot.elements.count
            if !r.secret && (r.press || r.edit || r.focused || Self.contextRoles.contains(r.role)) {
                shot.stamps[at] = ControlStamp(observed: v, editable: r.edit)
                if let linkedCaption { shot.linkedLabels[at] = linkedCaption }
            }
            if r.role == "AXRow", r.shown, !r.secret, let parent,
               shot.elements[parent].role == "AXTable",
               let index = v[15] as? Int, index >= 0, index < Int.max {
                shot.indexedRows[at] = index
            }
            shot.elements.append(r)
            shot.indexCaption(at)
            shot.refs.append(e)
            if r.shown, !frame.isNull, !visible.contains(frame) {
                shot.fragments[at] = visible.intersection(frame)
            }
            shot.frames.append(frame)
            // 长列表只看露出来的行；滚到别处再读，几万行的表也不会拖慢。
            let rows = v[13] as? [AXUIElement]
            let kids = (role == "AXTable" || role == "AXOutline" || role == "AXList") && rows?.isEmpty == false ? rows : v[12] as? [AXUIElement]
            if let kids {
                let room = max(0, limit + 256 - queue.count)
                if kids.count > room { shot.partial = true }
                let clip = role == "AXScrollArea" && !frame.isNull ? visible.intersection(frame) : visible
                for k in kids.prefix(room) where seen.insert(k).inserted { queue.append((k, at, clip)) }
            }
        }
        // Prefer a real static caption. When the only children are cell
        // editors, give the row its own address, independent of scrolling.
        for (raw, index) in shot.indexedRows {
            if shot.captions[raw] == nil && shot.elements[raw].label.isEmpty {
                shot.elements[raw].label = L("第\(index + 1)行", "Row \(index + 1)")
            }
        }
        // Publishing a mixed tree would attribute another tab's elements to
        // the original document. Discard it, including on cancellation.
        guard !Task.isCancelled, !DesktopSession.unavailable,
              let focused = focusedWindow(root), CFEqual(window, focused),
              WindowIdentity.read(pid, focused) == identity,
              LiveScene.Focus(root) == focus, LiveScene.current(sample) else {
            LiveScene.invalidate()
            return Shot(stale: true, partial: true, ms: Ledger.now - begun)
        }
        shot.ms = Ledger.now - begun
        return shot
    }

    /// 按位置问到的单个控件。不能点也不能写的，返回空。
    static func look(_ e: AXUIElement) -> Hit? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, attributeNames as CFArray, [], &out) == .success,
              let v = out as? [AnyObject], v.count == attributeNames.count,
              let p = AXGeometry.point(v[9]), let s = AXGeometry.size(v[10]) else { return nil }
        func text(_ k: Int) -> String { (v[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        var r = Raw()
        r.role = role(text(0), subrole: text(1))
        r.edit = editable.contains(r.role)
        r.press = pressable.contains(r.role) || (!r.edit && maybe.contains(r.role) && actions(e).contains(kAXPressAction))
        guard r.edit || r.press, text(0) != "AXSecureTextField", text(1) != "AXSecureTextField", ![text(2), text(3), text(11), text(6)].contains(where: AX.sensitiveName),
              let stamp = ControlStamp(observed: v, editable: r.edit) else { return nil }
        r.label = [text(2), text(3), text(11)].first { !$0.isEmpty } ?? (r.edit ? "" : text(5))
        r.ident = text(6)
        r.value = value(v[4])
        r.enabled = (v[7] as? Bool) ?? true
        r.focused = (v[8] as? Bool) ?? false
        return Hit(element: e, node: r, frame: CGRect(origin: p, size: s), stamp: stamp)
    }

    static func visible(_ frame: CGRect, inside clip: CGRect) -> Bool {
        let part = frame.intersection(clip)
        return part.width > 1 && part.height > 1
    }

    private static func value(_ v: AnyObject) -> String {
        switch v {
        case let s as String: String(s.prefix(2000)).trimmingCharacters(in: .whitespacesAndNewlines)
        case let n as NSNumber: n.stringValue
        default: ""
        }
    }

    private static func string(_ e: AXUIElement, _ k: String) -> String {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(e, k as CFString, &v)
        return v as? String ?? ""
    }

    /// 网页输入框的内部名字。提示词天天在变，靠它才认得出哪个是搜索框。
    /// 样式名会随状态变，只取说明用途的那一个，编号才稳定。
    private static func webName(_ e: AXUIElement) -> String {
        let id = string(e, "AXDOMIdentifier")
        if !id.isEmpty { return String(id.prefix(40)) }
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(e, "AXDOMClassList" as CFString, &v)
        return (v as? [String])?.first { $0.lowercased().contains("search") }.map { String($0.prefix(40)) } ?? ""
    }

    static func child(_ e: AXUIElement, _ k: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func focusedWindow(_ app: AXUIElement, fallback: Bool = true) -> AXUIElement? {
        // A locked or unavailable desktop can return the application itself
        // for every attribute including the focused window and its children.
        for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let w = child(app, key), !CFEqual(w, app) { return w }
        }
        guard fallback else { return nil }
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
        return (v as? [AXUIElement])?.first { !CFEqual($0, app) }
    }

    private static func openMenu(_ focused: AXUIElement?) -> AXUIElement? {
        var e: AXUIElement? = focused
        for _ in 0..<6 {
            guard let x = e else { return nil }
            if string(x, kAXRoleAttribute) == "AXMenu" { return x }
            e = child(x, kAXParentAttribute)
        }
        return nil
    }

    static func actions(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(e, &names)
        return names as? [String] ?? []
    }

    // MARK: 动手前后的对比

    /// 窗口的指纹：每个控件一个摘要，按它在树里的位置记名。
    /// 只比两次都看到的部分；自己会变的部分（时钟、动画、计数）认出来排除，不当作我们的功劳。
    struct Print: Sendable, Equatable {
        var windows = 0
        var marks: [Int: Int] = [:]
        var partial = false
        var valid = true
        var noise = Set<Int>()

        /// 与另一次相比不一样的位置。
        func differs(_ old: Print) -> Set<Int> {
            var out = Set<Int>()
            for (k, v) in marks { if let o = old.marks[k] { if o != v { out.insert(k) } } else if !old.partial { out.insert(k) } }
            if !partial { for k in old.marks.keys where marks[k] == nil { out.insert(k) } }
            return out
        }

        func changed(from old: Print, except flicker: Set<Int> = []) -> Bool {
            valid && old.valid && (windows != old.windows || !differs(old).subtracting(old.noise).subtracting(flicker).isEmpty)
        }
    }

    static func print(of shot: Shot, windows: Int = 0) -> Print {
        var out = Print(windows: windows, partial: shot.partial || shot.elements.count > 500, valid: !shot.stale)
        var keys: [Int] = [], nth: [Int: Int] = [:]
        out.marks.reserveCapacity(500)
        for r in shot.elements.prefix(500) {
            let up = r.parent.map { keys.indices.contains($0) ? keys[$0] : 0 } ?? 0
            var h = Hasher()
            h.combine(up); h.combine(r.role); h.combine(r.ident)
            let base = h.finalize()
            nth[base, default: 0] += 1
            h = Hasher()
            h.combine(base); h.combine(nth[base])
            let key = h.finalize()
            keys.append(key)
            h = Hasher()
            h.combine(still(r.label)); h.combine(still(r.value)); h.combine(r.enabled); h.combine(r.focused); h.combine(r.shown)
            out.marks[key] = h.finalize()
        }
        return out
    }

    /// 钟点一直在走，变了不说明什么。
    private static func still(_ s: String) -> String {
        s.contains(":") && s.count < 60 ? s.replacing(#/\d{1,2}:\d{2}(:\d{2})?/#, with: "时刻") : s
    }

    static func print(_ pid: pid_t) async -> Print {
        if pid == getpid() { return await MainActor.run { fingerprint(pid) } }
        let work = Task.detached(priority: .userInitiated) { fingerprint(pid) }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    private static func fingerprint(_ pid: pid_t) -> Print {
        let shot = read(pid, 500, 0.4)
        guard !shot.stale, !Task.isCancelled, !DesktopSession.unavailable else { return Print(partial: true, valid: false) }
        var v: CFTypeRef?
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &v) == .success,
              let windows = v as? [AXUIElement] else { return Print(partial: true, valid: false) }
        return print(of: shot, windows: windows.count)
    }

    /// 动手之前的底稿。两处找「自己会动的」：连看两眼之间，以及上次看完到现在、我们什么都没做的这段时间里。
    static func baseline(_ pid: pid_t, rest: Print?) async -> Print {
        let a = await print(pid)
        if Task.isCancelled { return a }
        try? await Task.sleep(for: .milliseconds(30))
        if Task.isCancelled { return a }
        var b = await print(pid)
        b.noise = b.differs(a)
        // 差得太多说明已经换了一屏，那段时间的比较没有意义。
        if let d = rest.map({ b.differs($0) }), d.count * 4 < b.marks.count { b.noise.formUnion(d) }
        return b
    }

    /// 真的变了吗？看见变化后再看一眼：还在自己跳的不算，留下来的才算。
    static func proven(_ pid: pid_t, since old: Print) async -> (Bool, Print) {
        let a = await print(pid)
        guard a.changed(from: old) else { return (false, a) }
        try? await Task.sleep(for: .milliseconds(30))
        let b = await print(pid)
        return (b.changed(from: old, except: b.differs(a)), b)
    }

    /// 网页类应用默认不把页面内容交给辅助功能，需要先打声招呼。
    @MainActor private static var woken = Set<pid_t>()
    @MainActor static func wake(_ app: NSRunningApplication) {
        if woken.count > 128 { woken.removeAll() }
        guard woken.insert(app.processIdentifier).inserted else { return }
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 0.12)
        AXUIElementSetAttributeValue(e, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let chromium = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi"]
        if chromium.contains(where: { app.bundleIdentifier?.hasPrefix($0) == true }) {
            AXUIElementSetAttributeValue(e, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}

enum AXGeometry {
    static func point(_ v: AnyObject) -> CGPoint? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ v: AnyObject) -> CGSize? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static func frame(_ e: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s, let pt = point(p), let sz = size(s) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
}
