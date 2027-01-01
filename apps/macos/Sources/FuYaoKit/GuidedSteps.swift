import Foundation
#if !FUYAO_PORTABLE
import AppKit
#endif

/// A named walkthrough is deliberately much smaller than an action plan.
/// It can move a cursor between labels. It has no keyboard, mouse, file or
/// inference capability. The host resolves one label at a time in a live window.
struct GuidedSteps: Equatable, Sendable {
    let labels: [String]
    private(set) var position = 0
    private(set) var marker: UUID?
    var label: String { labels[position] }
    var ordinal: Int { position + 1 }

    init?(_ commands: [Parsed.Command]) {
        guard (2...12).contains(commands.count) else { return nil }
        var labels: [String] = []
        for command in commands {
            guard case .point(let label) = command, !label.isEmpty, label.count <= 72,
                  !label.contains(where: \.isNewline) else { return nil }
            labels.append(label)
        }
        self.labels = labels
    }

    mutating func displayed(_ id: UUID) { marker = id }

    /// An old pointer-up may arrive after a spoken navigation command.
    /// Only the current, unconsumed marker can advance.
    mutating func consume(_ id: UUID) -> Bool {
        guard id == marker else { return false }
        marker = nil
        return true
    }

    mutating func move(_ direction: Guide) -> Bool {
        marker = nil
        switch direction {
        case .walkNext:
            guard ordinal < labels.count else { return false }
            position += 1
        case .walkBack: position = max(0, position - 1)
        case .walkRepeat: break
        default: return false
        }
        return true
    }
}

extension Parsed.Command {
    var walkDirection: Guide? {
        switch self {
        case .guide(let action) where [.walkNext, .walkBack, .walkRepeat, .walkEnd].contains(action): action
        default: nil
        }
    }
}

#if !FUYAO_PORTABLE
@MainActor
struct WindowWalk {
    let window: Actuator.Window
    var steps: GuidedSteps
    var spoken: Bool
    var hint: String?
    var lastManualAdvance: ContinuousClock.Instant?
    var label: String { steps.label }

    func matches(_ current: Actuator.Window) -> Bool {
        window.pid == current.pid && CFEqual(window.window, current.window) && window.identity == current.identity
    }
}

extension TaskEngine {
    public struct GuideProgress: Equatable, Sendable {
        public let number, count: Int
        public let marker: UUID
        var prefix: String { "\(number)/\(count)" }
    }

    public var guideProgress: GuideProgress? {
        guard let steps = walk?.steps, let marker = steps.marker else { return nil }
        return GuideProgress(number: steps.ordinal, count: steps.labels.count, marker: marker)
    }

    public func endWalk() {
        walkTimeout?.cancel()
        walkTimeout = nil
        walk = nil
    }

    func renewWalk() {
        walkTimeout?.cancel()
        walkTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self, self.walk != nil else { return }
            self.endWalk()
            self.clearNumbers()
            self.onClear()
            if !self.busy { self.notice = nil }
        }
    }

    /// A manual hit requests a new local hint, never an action and never a
    /// model turn. Wait for mouse-up so a drag off the button cannot advance.
    public func visitedGuideMarker(_ id: UUID) {
        guard interaction == .guide, !busy, !hearing, question == nil, confirmation == nil,
              consent == nil, walk?.steps.consume(id) == true else { return }
        moveInGuide(.walkNext, clicked: true)
    }

    public func moveInGuide(_ direction: Guide, clicked: Bool = false) {
        guard let current = walk, interaction == .guide, !busy, question == nil, !hearing,
              Parsed.Command.guide(direction).walkDirection != nil else { return }
        voice.hush()
        onClear()
        clearNumbers()
        notice = nil
        let parsed = Parsed(commands: [.guide(direction)], unresolved: [])
        _ = startDirect(parsed, after: pilot, spoken: current.spoken, afterClick: clicked)
    }

    func walkCommands(_ requested: [Parsed.Command], window: Actuator.Window?, spoken: Bool, clicked: Bool) throws -> [Parsed.Command] {
        if let first = requested.first, requested.count == 1, let movement = first.walkDirection {
            guard var current = walk, interaction == .guide else { throw AX.Failure.changed }
            // A voice acknowledgment may arrive a fraction after the same
            // physical click. In that case, reiterate the newly visible step.
            let duplicate = spoken && !clicked && movement == .walkNext &&
                current.lastManualAdvance.map { $0.duration(to: .now) < .milliseconds(650) } == true
            guard current.steps.move(duplicate ? .walkRepeat : movement) else {
                let end = movement == .walkEnd ? L("已结束指引。", "Guidance stopped.")
                    : L("这是最后一步。", "That was the last step.")
                endWalk()
                notice = Notice(text: end)
                return []
            }
            guard let window, current.matches(window) else { throw AX.Failure.changed }
            current.spoken = current.spoken || spoken
            current.hint = nil
            current.lastManualAdvance = clicked ? .now : nil
            walk = current
        } else if let sequence = GuidedSteps(requested), interaction == .guide {
            guard let window else { throw AX.Failure.noWindow }
            walk = WindowWalk(window: window, steps: sequence, spoken: spoken)
        } else {
            return requested
        }
        guard let walk else { throw AX.Failure.changed }
        renewWalk()
        return [.point(walk.label)]
    }

    func guideLine(_ visible: String) -> String {
        guard let progress = guideProgress, let hint = walk?.hint else { return visible }
        return L("第 \(progress.number) 步，共 \(progress.count) 步。", "Step \(progress.number) of \(progress.count). ") +
            hint +
            (progress.number == 1 ? L("说“下一步”继续。", " Say “next” to continue.") : "")
    }
}

#endif

/// Coordinates here use the AX top-left origin. Only an ordinary click counts
/// as visiting a guide. Selecting text, dragging away and clicking the bubble
/// itself are deliberately not treated as confirmation of anything.
public struct GuidePress: Sendable {
    private let marker: UUID
    private let origin: CGPoint
    private let control: CGRect

    public init?(marker: UUID, at point: CGPoint, in control: CGRect) {
        guard control.isUsable, control.contains(point) else { return nil }
        self.marker = marker
        origin = point
        self.control = control
    }

    public func released(at point: CGPoint, in current: CGRect, marker: UUID?) -> UUID? {
        guard marker == self.marker, current == control, control.contains(point),
              hypot(point.x - origin.x, point.y - origin.y) <= 5 else { return nil }
        return marker
    }
}

/// Evidence from one end of a manual click. Geometry alone cannot create
/// this value outside FuYaoKit. It carries no permission to perform an edit.
public struct GuideContact: Sendable {
    private let press: GuidePress
    private let marker: UUID
    private let point: CGPoint
    private let frame: CGRect
    private let since, event: TimeInterval

    static func fresh(since: TimeInterval, event: TimeInterval, now: TimeInterval) -> Bool {
        since > 0 && since <= event && event <= now && now - event <= 0.25
    }

    init?(marker: UUID, at point: CGPoint, displayed: CGRect, observed: CGRect?,
          since: TimeInterval, event: TimeInterval, now: TimeInterval) {
        guard observed == displayed, Self.fresh(since:since,event:event,now:now),
              let press = GuidePress(marker:marker,at:point,in:displayed) else { return nil }
        self.press = press
        self.marker = marker
        self.point = point
        self.frame = displayed
        self.since = since
        self.event = event
    }

    public func follows(_ point: CGPoint, frame: CGRect, marker: UUID) -> Bool {
        press.released(at:point,in:frame,marker:marker) != nil
    }

    public func released(_ end: GuideContact?) -> UUID? {
        guard let end, end.since == since, end.event >= event else { return nil }
        return press.released(at:end.point,in:end.frame,marker:end.marker)
    }
}
