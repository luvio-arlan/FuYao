import AppKit
import Synchronization

/// Extra latency protection while a desktop task owns input. Use only an
/// existing grant. Never prompt, modify an event, read a key code or retain
/// the event. NSEvent remains the fallback when the tap is unavailable.
public final class TakeoverWatch: Sendable {
    private let active = Mutex(true)
    private let signal: @Sendable (Double) -> Bool

    fileprivate init(signal: @escaping @Sendable (Double) -> Bool) {
        self.signal = signal
    }

    public func stop() { active.withLock { $0 = false } }

    fileprivate func start() {
        Thread.detachNewThread { [self] in
            Thread.current.name = "FuYao.Input"
            Thread.current.qualityOfService = .userInteractive
            listen()
        }
    }

    /// Confined to the callback's run loop.
    private final class Events {
        let watch: TakeoverWatch
        var gesture = TakeoverMovement()
        init(_ watch: TakeoverWatch) { self.watch = watch }

        func receive(_ type: CGEventType, _ event: CGEvent) {
            guard watch.active.withLock({ $0 }) else { return }
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                watch.stop()
                return
            }
            let target = event.getIntegerValueField(.eventTargetUnixProcessID)
            guard target > 0, target != Int64(getpid()),
                  event.getIntegerValueField(.eventSourceUserData) != Keys.mine else { return }
            var at = Double(event.timestamp) / 1_000_000_000
            switch type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                guard gesture.move(dx:CGFloat(event.getIntegerValueField(.mouseEventDeltaX)),
                                   dy:CGFloat(event.getIntegerValueField(.mouseEventDeltaY)),time:at),
                      let onset = gesture.onset else { return }
                at = onset
            case .scrollWheel:
                let x = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
                let y = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
                guard abs(x) + abs(y) >= 2 else { return }
            case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown: break
            default: return
            }
            if watch.signal(at * 1000) { watch.stop() }
        }
    }

    private func listen() {
        guard active.withLock({ $0 }), CGPreflightListenEventAccess() else { return }
        let kinds: [CGEventType] = [.mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged,
                                    .scrollWheel,.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let events = Events(self)
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                Unmanaged<Events>.fromOpaque(context).takeUnretainedValue().receive(type,event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap:.cgAnnotatedSessionEventTap, place:.headInsertEventTap,
                                          options:.listenOnly, eventsOfInterest:mask, callback:callback,
                                          userInfo:Unmanaged.passUnretained(events).toOpaque()) else { return }
        defer { CFMachPortInvalidate(tap) }
        guard let source = CFMachPortCreateRunLoopSource(nil,tap,0) else { return }
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop,source,kCFRunLoopDefaultMode)
        withExtendedLifetime(events) {
            while active.withLock({ $0 }) {
                if CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.25,true) == .finished { break }
            }
            CFRunLoopRemoveSource(loop,source,kCFRunLoopDefaultMode)
        }
    }
}

extension TaskEngine {
    public var takeoverGeneration: UInt64? {
        guard yieldsToInput, taskId != nil, rev > 0 else { return nil }
        return deliveryGate.monitor()
    }

    public func watchTakeover() -> TakeoverWatch? {
        guard yieldsToInput, let token = deliveryGate.monitor() else { return nil }
        let watch = TakeoverWatch { [weak self, deliveryGate] at in
            guard let early = deliveryGate.interrupt(token,at:at) else { return false }
            Task(priority:.userInitiated) { @MainActor in
                guard deliveryGate.pending(early) else { return }
                self?.takeOver()
            }
            return true
        }
        watch.start()
        return watch
    }
}
