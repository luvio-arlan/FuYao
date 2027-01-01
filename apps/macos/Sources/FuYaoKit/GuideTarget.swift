import AppKit

/// Read-only capability held by the overlay. There is deliberately no method
/// for activating a target, dispatching key events or reading an editable value.
@MainActor
public struct GuideTarget {
    public let note: String
    public let original: CGRect
    public let directions: String
    public let step: TaskEngine.GuideProgress?
    private let anchor: Actuator.Window
    private let element: AXUIElement
    private let role: String
    private let name: String
    var label: String { name }
    private let identity: [String]
    private let path: ControlPath
    public var pid: pid_t { anchor.pid }

    init?(window: Actuator.Window, shot: Scan.Shot, raw: Int, note: String, step: TaskEngine.GuideProgress? = nil) {
        self.step = step
        guard window.matches(shot),
              shot.refs.indices.contains(raw), shot.elements.indices.contains(raw), shot.frames.indices.contains(raw) else { return nil }
        let value = shot.elements[raw]
        guard value.shown, !value.secret, !AX.protected(shot.refs[raw]) else { return nil }
        self.anchor = window
        self.element = shot.refs[raw]
        self.original = shot.displayFrame(raw)
        self.role = value.role
        let fields = ControlStamp.describe(shot.refs[raw])
        guard ControlStamp.role(of: fields) == value.role,
              shot.stamps[raw]?.agrees(with: fields, initial: nil, typing: false) != false else { return nil }
        guard let path = ControlPath(shot: shot, raw: raw) else { return nil }
        self.path = path
        self.identity = fields
        self.name = Self.controlName(shot.refs[raw], value.role, fields)
        self.note = String(note.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(96))
        let title = name.isEmpty ? value.label : name
        let brief = title.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard let bounds = AX.frame(window.window), let location = GuideLocation(control: original, window: bounds) else { return nil }
        self.directions = location.describe(brief)
        guard AX.frame(element) == shot.frames[raw], currentFrame == original else { return nil }
        if !value.label.isEmpty && !name.isEmpty && !value.edit && ["AXButton", "AXLink"].contains(role) &&
            !value.label.localizedCaseInsensitiveContains(name) && !name.localizedCaseInsensitiveContains(value.label) { return nil }
    }

    private static func controlName(_ e: AXUIElement, _ role: String, _ fields: [String]) -> String {
        if !fields[2].isEmpty { return fields[2] }
        if !fields[3].isEmpty { return fields[3] }
        if role == "AXStaticText" { return AX.attr(e, kAXValueAttribute) ?? "" }
        return ""
    }

    public var currentFrame: CGRect? {
        guard anchor.current(), anchor.contains(element), !AX.protected(element),
              ControlStamp.describe(element) == identity, path.current(),
              Self.controlName(element, role, identity) == name,
              let bounds = AX.frame(anchor.window) else { return nil }
        return path.visibleFrame(in: bounds)
    }

    /// A guide is click-through. Require the live recipient, including
    /// passive children of the original control, on both down and up.
    public func contact(at point: CGPoint, displayed: CGRect, since: TimeInterval,
                        event: TimeInterval, process: Int64) -> GuideContact? {
        guard let marker = step?.marker, process == Int64(pid),
              GuideContact.fresh(since:since,event:event,now:ProcessInfo.processInfo.systemUptime),
              displayed.isUsable, displayed.contains(point),
              Float(point.x).isFinite, Float(point.y).isFinite,
              !DesktopSession.unavailable, anchor.app.isActive, AX.may(anchor.app.bundleIdentifier)
        else { return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
              let hit, anchor.contains(hit), !AX.protected(hit),
              Actuator.Binding.leads(from:hit,to:element),
              let frame = currentFrame, anchor.app.isActive, !DesktopSession.unavailable else { return nil }
        return GuideContact(marker:marker,at:point,displayed:displayed,observed:frame,
                            since:since,event:event,now:ProcessInfo.processInfo.systemUptime)
    }

    /// Some AX providers omit movement notifications. The platform also
    /// revalidates on input and expires the overlay even on those providers.
    public func observeGeometry(using observer: AXObserver) {
        let windowChanges = [kAXWindowMovedNotification, kAXWindowResizedNotification,
                             kAXUIElementDestroyedNotification, kAXTitleChangedNotification]
        let changes = [kAXMovedNotification, kAXResizedNotification, kAXTitleChangedNotification,
                       kAXUIElementDestroyedNotification]
        for n in windowChanges { AXObserverAddNotification(observer, anchor.window, n as CFString, nil) }
        for n in changes { AXObserverAddNotification(observer, element, n as CFString, nil) }
        AXObserverAddNotification(observer, AXUIElementCreateApplication(anchor.pid), kAXFocusedWindowChangedNotification as CFString, nil)
    }
}
