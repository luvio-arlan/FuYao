import AppKit
import ApplicationServices
import CoreFFI

/// 辅助功能操作。全部走控件语义接口：不移动用户的鼠标，不抢焦点。
@MainActor
public enum AX {
    #if DEBUG || FUYAO_DEV
    /// 只操作自己的练习窗口。系统照样管着别的应用，这里开了也碰不到。
    static var rehearsing = false
    #else
    static let rehearsing = false
    #endif

    /// 至少能操作一个应用。macOS 27.3 起可以只开放几个，这里为真不等于哪个都行。
    public static var trusted: Bool { rehearsing || AXIsProcessTrusted() }

    /// 哪个应用都能操作。
    public static var everywhere: Bool {
        if #available(macOS 27.3, *) { return rehearsing || check(fuya_ax_all_apps(), ask: false) }
        return trusted
    }

    /// 能不能操作这一个。随时可能被用户改掉，用的时候现查，不缓存。
    public static func may(_ id: String?) -> Bool {
        if #available(macOS 27.3, *), !rehearsing {
            guard let id else { return everywhere }
            return check(id as CFString, ask: false)
        }
        return trusted
    }

    /// 请系统当面问用户。给了应用就只问这一个；没给，由用户在系统的弹窗里挑。
    /// 问过之后，扶摇才会出现在系统设置「＋」里的「最近请求」。
    public static func ask(_ id: String?) {
        if #available(macOS 27.3, *), let id { _ = check(id as CFString, ask: true) } else {
            _ = AXIsProcessTrustedWithOptions([fuya_ax_prompt_option() as String: true] as CFDictionary)
        }
    }

    /// 系统能不能只开放指定的应用。
    nonisolated public static var perApp: Bool { if #available(macOS 27.3, *) { true } else { false } }

    static func scopedOptions(_ key: CFString?, target: CFString?, ask: Bool) -> [String: Any]? {
        guard let key, let target, CFStringGetLength(key) > 0, CFStringGetLength(target) > 0,
              !CFEqual(key, fuya_ax_prompt_option()) else { return nil }
        return [fuya_ax_prompt_option() as String: ask, key as String: target]
    }

    @available(macOS 27.3, *)
    private static func check(_ target: CFString?, ask: Bool) -> Bool {
        guard let options = scopedOptions(fuya_ax_target_option(), target: target, ask: ask) else { return false }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// 这个按键是扶摇自己投出去的。
    nonisolated public static func isMine(_ e: NSEvent) -> Bool { e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Keys.mine }

    public enum Failure: LocalizedError {
        case interrupted, changed, unverifiedPoint, notTrusted, noWindow, notFound(String), ambiguous(String, Int), refused, secret, menu(String, [String])
        /// 还没动手，只是眼前的界面和刚才看到的不一样了。重看一眼就能接着做。
        var passing: Bool {
            switch self {
            case .changed, .unverifiedPoint, .noWindow: true
            default: false
            }
        }

        public var errorDescription: String? {
            switch self {
            case .interrupted: L("屏幕锁上了，我先停在这里。", "The desktop is locked or unavailable. Stopped.")
            case .changed: L("界面刚刚变了，我先停下来了。看一眼，再说一次就行。", "The target changed. Check it before trying again.")
            case .unverifiedPoint: L("那个位置被别的东西挡住了，点不到。", "Couldn’t verify the click location. Check if the control is covered.")
            case .notTrusted: L("还没有允许扶摇操作这个应用。", "Allow FuYao to control this app first.")
            case .noWindow: L("没看到能操作的窗口。先打开它，再说一次。", "No window is available to control.")
            case .notFound(let s): L("没有找到「\(s)」。", "Couldn’t find “\(s)”.")
            case .ambiguous(let s, let n): L("找到了 \(n) 个「\(s)」，请说得更具体。", "Found \(n) matches for “\(s)”. Please be more specific.")
            case .refused: L("这个应用没有反应。", "The app didn’t accept this action.")
            case .secret: L("密码这类内容，请你自己输入。", "Enter this protected field yourself.")
            case .menu(let s, let near): L("菜单里没有「\(s)」。可选项目有\(near.prefix(24).joined(separator: "、"))。", "“\(s)” isn’t in this menu. Available items include \(near.prefix(24).joined(separator: ", ")).")
            }
        }
    }

    static func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func app(_ pid: pid_t) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.5)
        return a
    }

    static func window(_ pid: pid_t) -> AXUIElement? {
        guard !DesktopSession.unavailable else { return nil }
        return Scan.focusedWindow(app(pid), fallback: false)
    }

    public static func frame(_ e: AXUIElement) -> CGRect? { AXGeometry.frame(e) }

    /// 广度优先，限时；超时如实返回已看到的部分。
    static func walk(_ root: AXUIElement, budget: TimeInterval = 0.8, _ visit: (AXUIElement) -> Bool) {
        let end = Date().addingTimeInterval(budget)
        var queue = [root]
        var seen = Set([root])
        var i = 0
        while i < queue.count, Date() < end {
            let e = queue[i]
            i += 1
            if !visit(e) { return }
            if let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) {
                for child in kids.prefix(max(0, 5_000 - queue.count)) where seen.insert(child).inserted {
                    queue.append(child)
                }
            }
        }
    }

    static func label(_ e: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
            .compactMap { (attr(e, $0) as String?)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ key: CFString, _ value: CFTypeRef, way: DeliveryWay = .axSet) -> AXError {
        (try? Delivery.post(way) { AXUIElementSetAttributeValue(element, key, value) }) ?? .apiDisabled
    }

    static func perform(_ element: AXUIElement, _ action: CFString) -> AXError {
        (try? Delivery.post(.axAction) { AXUIElementPerformAction(element, action) }) ?? .apiDisabled
    }

    static func press(_ e: AXUIElement) throws {
        switch perform(e, kAXPressAction as CFString) {
        case .success: return
        case .apiDisabled: throw Failure.notTrusted
        default: throw Failure.refused
        }
    }

    /// 按标签找可点的控件。多个同名时不猜。
    static func find(_ text: String, pid: pid_t) throws -> AXUIElement {
        guard let w = window(pid) else { throw Failure.noWindow }
        var exact: [AXUIElement] = [], partial: [AXUIElement] = []
        walk(w) { e in
            var names: CFArray?
            guard AXUIElementCopyActionNames(e, &names) == .success, (names as? [String])?.contains(kAXPressAction) == true else { return true }
            let l = label(e)
            if l.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
                exact.append(e)
            } else if l.contains(where: { $0.localizedCaseInsensitiveContains(text) && $0.count <= text.count + 12 }) {
                partial.append(e)
            }
            return true
        }
        let hits = exact.isEmpty ? partial : exact
        guard let first = hits.first else { throw Failure.notFound(text) }
        guard hits.count == 1 else { throw Failure.ambiguous(text, hits.count) }
        return first
    }

    /// 菜单命令按快捷键寻址，与界面语言无关，也不需要应用在前台。
    static let menuKeys: [String: (String, Int)] = [
        "close_tab": ("W", 0), "close_window": ("W", 1), "new_tab": ("T", 0), "back": ("[", 0), "forward": ("]", 0),
        "reload": ("R", 0), "zoom_in": ("+", 0), "zoom_out": ("-", 0), "zoom_reset": ("0", 0), "minimize": ("M", 0),
        "next_tab": ("]", 1), "prev_tab": ("[", 1),
    ]

    static func menuItem(_ command: String, pid: pid_t) throws -> AXUIElement {
        guard let bar = element(app(pid), kAXMenuBarAttribute) else { throw Failure.noWindow }
        guard let (char, mods) = menuKeys[command] else { throw Failure.notFound(command) }
        var hit: AXUIElement?
        walk(bar) { e in
            let c: String? = attr(e, kAXMenuItemCmdCharAttribute)
            let m: Int = attr(e, kAXMenuItemCmdModifiersAttribute) ?? 0
            if c?.uppercased() == char, m == mods, (attr(e, kAXEnabledAttribute) as Bool?) != false { hit = e }
            // 单窗口应用没有「关闭标签」，⌘W 就是关窗口。
            return hit == nil
        }
        if hit == nil, command == "close_window" { return try menuItem("close_tab", pid: pid) }
        guard let hit else { throw Failure.notFound(L("这个命令", "this command")) }
        return hit
    }

    /// 按名字逐层找菜单：`文件 > 新建`。省略号和大小写不计较，其余不猜。
    static func menu(path: String, pid: pid_t) throws -> AXUIElement {
        guard var node = element(app(pid), kAXMenuBarAttribute) else { throw Failure.noWindow }
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces).lowercased() }
        let parts = path.split(whereSeparator: { ">›→/".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw Failure.notFound(L("菜单", "menu")) }
        for p in parts {
            var kids: [AXUIElement] = attr(node, kAXChildrenAttribute) ?? []
            if kids.count == 1, attr(kids[0], kAXRoleAttribute) == "AXMenu" { kids = attr(kids[0], kAXChildrenAttribute) ?? [] }
            let named = kids.compactMap { k in (attr(k, kAXTitleAttribute) as String?).map { (k, $0) } }.filter { !$0.1.isEmpty }
            let hits = named.filter { plain($0.1) == plain(p) }
            guard let hit = hits.first else { throw Failure.menu(p, named.map(\.1)) }
            node = hit.0
        }
        guard (attr(node, kAXEnabledAttribute) as Bool?) != false else { throw Failure.refused }
        return node
    }

    /// 菜单栏里此刻能用的命令，一行一个菜单。只读标题，不打开菜单。
    /// 历史记录、书签、窗口这几个菜单里是用户的内容，只留带快捷键的固定命令。
    /// 一次取齐要用的几样属性，离开主线程读，慢的应用也卡不住界面。
    @concurrent nonisolated static func menus(_ pid: pid_t, budget: Double = 0.25) async -> [String] {
        func read(_ e: AXUIElement, _ keys: [String]) -> [AnyObject] {
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, [], &values) == .success else { return [] }
            return values as? [AnyObject] ?? []
        }
        func kids(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success ? v as? [AXUIElement] ?? [] : []
        }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.2)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &raw) == .success, let raw,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return [] }
        let clock = ContinuousClock(), end = clock.now + .seconds(budget)
        let personal: Set<String> = ["历史记录", "书签", "窗口", "最近使用", "history", "bookmarks", "window", "recent", "收藏"]
        var out: [String] = []
        // 第一个是苹果菜单，属于系统，不列。
        for top in kids(raw as! AXUIElement).dropFirst() {
            guard clock.now < end, !Task.isCancelled else { break }
            guard let name = read(top, [kAXTitleAttribute]).first as? String, !name.isEmpty, let menu = kids(top).first else { continue }
            let fixed = personal.contains(name.lowercased())
            var items: [String] = []
            for item in kids(menu) {
                guard clock.now < end, items.count < 24 else { break }
                let v = read(item, [kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemCmdCharAttribute])
                guard v.count == 3, let title = v[0] as? String, !title.isEmpty, title.count <= 24, v[1] as? Bool != false else { continue }
                if fixed, (v[2] as? String)?.isEmpty != false { continue }
                items.append(title)
            }
            if !items.isEmpty { out.append("\(name) > \(items.joined(separator: "、"))") }
        }
        return out
    }

    /// 窗口里最大的那块能滚的地方。
    @MainActor struct Scroller {
        let bar: AXUIElement, area: AXUIElement

        /// 内容此刻停在哪：相对外框的位置，和看得见的第一个字。读不到就是空的。
        /// 不看滚动条的数字：内容不满一屏时，那个数字照样能改，画面却没动。
        var place: [CGFloat] {
            guard let doc = (attr(area, kAXContentsAttribute) as [AXUIElement]?)?.first, let d = frame(doc), let a = frame(area) else { return [] }
            var out = [d.minY - a.minY, d.minX - a.minX]
            var v: CFTypeRef?, r = CFRange()
            if AXUIElementCopyAttributeValue(doc, kAXVisibleCharacterRangeAttribute as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID(),
               AXValueGetValue(v as! AXValue, .cfRange, &r) { out.append(CGFloat(r.location)) }
            return out
        }

        static func moved(_ a: [CGFloat], _ b: [CGFloat]) -> Bool { zip(a, b).contains { abs($0 - $1) > 0.5 } }
    }

    /// 这个控件所在的那一块，往上找最近的能滚的外框。
    static func scroller(around e: AXUIElement, across: Bool) -> Scroller? {
        var up: AXUIElement? = e
        for _ in 0..<16 {
            guard let item = up else { return nil }
            if attr(item, kAXRoleAttribute) == kAXScrollAreaRole, let bar = element(item, across ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute) { return Scroller(bar: bar, area: item) }
            up = element(item, kAXParentAttribute)
        }
        return nil
    }

    static func scroller(_ pid: pid_t) -> Scroller? {
        guard let w = window(pid) else { return nil }
        var best: (Scroller, CGFloat)?
        walk(w, budget: 0.4) { e in
            if attr(e, kAXRoleAttribute) == kAXScrollAreaRole, let bar = element(e, kAXVerticalScrollBarAttribute), let f = frame(e),
               f.width * f.height > best?.1 ?? 0 {
                best = (Scroller(bar: bar, area: e), f.width * f.height)
            }
            return true
        }
        return best?.0
    }

    #if DEBUG || FUYAO_DEV
    /// 走查用：滚动条的数字和内容的位置，不含内容本身。
    public static func probe(_ pid: pid_t) -> String {
        guard let s = scroller(pid) else { return "没有" }
        return "value \((attr(s.bar, kAXValueAttribute) as Double?) ?? -1) place \(s.place)"
    }
    #endif

    static func focused(_ pid: pid_t) -> AXUIElement? { element(app(pid), kAXFocusedUIElementAttribute) }
}
