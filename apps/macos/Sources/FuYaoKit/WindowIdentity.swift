import AppKit
import os

/// Window titles are not unique and a single AX window can be reused for
/// multiple documents. Keep the complete identity local to this process.
/// Only the ephemeral key is included in the core's disclosure envelope.
struct WindowIdentity: Equatable, Sendable {
    let pid: pid_t
    let handle: CFHashCode
    let title: String
    let document: String

    var instance: UInt64 = 0

    // Swift's process-local hash is only an opaque key. Live equality still requires
    // the retained AX object, application and unabridged document identity.
    var localKey: String {
        var h = Hasher()
        h.combine(pid)
        h.combine(instance)
        h.combine(handle)
        h.combine(title)
        h.combine(document)
        return String(UInt(bitPattern: h.finalize()), radix: 16)
    }

    /// Fetch the two attributes in a single AX round trip. No value is
    /// normal for a document-less app. A failed read is not an empty value.
    static func read(_ pid: pid_t, _ element: AXUIElement) -> Self? {
        guard pid > 0, !Task.isCancelled else { return nil }
        let keys = [kAXTitleAttribute, kAXDocumentAttribute] as CFArray
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &array) == .success,
              let attrs = array as? [AnyObject], attrs.count == 2 else { return nil }
        guard var result = decode(pid, handle: CFHash(element), attributes: attrs),
              let instance = ProcessInstances.token(pid) else { return nil }
        result.instance = instance
        return result
    }

    static func decode(_ pid: pid_t, handle: CFHashCode, attributes attrs: [AnyObject]) -> Self? {
        guard attrs.count == 2, pid > 0 else { return nil }
        func text(_ value: AnyObject) -> String? {
            if let string = value as? String { return string }
            if let url = value as? URL { return url.absoluteString }
            if value is NSNull { return "" }
            if CFGetTypeID(value) == AXValueGetTypeID() {
                var error: AXError = .failure
                guard AXValueGetValue(value as! AXValue, .axError, &error) else { return nil }
                if error == .noValue || error == .attributeUnsupported { return "" }
            }
            return nil
        }
        guard let title = text(attrs[0]), let document = text(attrs[1]) else { return nil }
        return .init(pid: pid, handle: handle, title: title, document: document)
    }
}

/// NSRunningApplication equality identifies a process across lookups, including
/// apps with no launchDate. Eviction makes an old binding unusable.
private enum ProcessInstances {
    private struct State {
        var next: UInt64 = 0
        var entries: [pid_t: (app: NSRunningApplication, token: UInt64)] = [:]
    }
    private static let state = OSAllocatedUnfairLock(uncheckedState: State())
    static func token(_ pid: pid_t) -> UInt64? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        return state.withLockUnchecked { state in
            if let old = state.entries[pid], old.app == app, !old.app.isTerminated { return old.token }
            if state.entries.count >= 128, let first = state.entries.min(by: { $0.value.token < $1.value.token }) {
                state.entries[first.key] = nil
            }
            state.next += 1
            state.entries[pid] = (app, state.next)
            return state.next
        }
    }
}

/// One sampled focus timeline, shared by the background scanner and live bindings.
/// An AX transport error cannot masquerade as a transition to "no focus".
enum LiveScene {
    struct Focus: Equatable {
        let element: AXUIElement?
        static func == (a: Self, b: Self) -> Bool {
            switch (a.element,b.element) {
            case let (.some(left), .some(right)): CFEqual(left, right)
            case (nil,nil): true
            default: false
            }
        }
        init?(_ app: AXUIElement) {
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) {
            case .success:
                guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                element = (value as! AXUIElement)
            case .noValue, .attributeUnsupported: element = nil
            default: return nil
            }
        }
    }

    private static let clock = OSAllocatedUnfairLock(uncheckedState: SceneClock<Focus>())
    static func invalidate() { clock.withLockUnchecked { $0.invalidate() } }

    static func capture(_ identity: WindowIdentity, focus: Focus, at: UInt64) -> SceneSample {
        let key = identity.localKey
        return clock.withLockUnchecked {
            $0.capture(instance: identity.instance, window: key, focus: focus, at: at)
        }
    }

    static func current(_ sample: SceneSample) -> Bool { clock.withLockUnchecked { $0.current(sample) } }
    @MainActor static func recheck(_ sample: SceneSample, pid: pid_t) -> Bool {
        guard current(sample) else { return false }
        let focus = Focus(AX.app(pid))
        return clock.withLockUnchecked { $0.recheck(sample, focus: focus) }
    }
    static func enrich(_ sample: SceneSample) -> SceneSample? { clock.withLockUnchecked { $0.enrich(sample) } }
}
