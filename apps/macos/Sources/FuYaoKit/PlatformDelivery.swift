import Foundation
import Synchronization

enum DeliveryWay: String, Sendable {
    case key, click, drag, wheel, open, terminate, save, trash, restore
    case axSet = "ax_set", axAction = "ax_action", returnFocus = "return_focus"
    var paired: Bool { self == .key || self == .click || self == .drag }
}

/// The sole local ordering point between a stop and the next platform call.
/// No AX, user callbacks, logging or async work inside the critical section.
final class DeliveryGate: Sendable {
    struct Owner: Equatable, Sendable {
        fileprivate let generation, correlation, expires: UInt64
    }

    enum Phase: Sendable {
        case single, down, more(UInt64), up(UInt64)
    }

    struct Mark: Sendable {
        let number: UInt64
        let claimTime: Double
        let way: DeliveryWay
        let phase: Phase
    }

    private struct State {
        var task: String?
        var since = 0.0
        var early: Stop?
        var revision: UInt64 = 0, generation: UInt64 = 0, lastCorrelation: UInt64 = 0
        var epoch: UInt64?
        var active: Owner?
        var held: Mark?
        var number: UInt64 = 0
        var previous: Double = 0
    }

    private let state = Mutex(State())

    func arm(_ task: String, revision: UInt64) {
        state.withLock {
            $0.task = task
            $0.since = Ledger.now
            $0.early = nil
            $0.revision = revision
            $0.generation += 1
            $0.lastCorrelation = 0
            $0.epoch = nil
        }
    }

    struct Stop: Equatable, Sendable {
        let input, frozen: Double
        let physical: Bool
        fileprivate let generation: UInt64
    }

    func monitor() -> UInt64? {
        state.withLock { $0.task == nil ? nil : $0.generation }
    }

    /// Voice prefetch can precede a task. A physical interruption, however,
    /// takes effect before the main actor has advanced its stop counter.
    func sharingGeneration() -> UInt64? {
        state.withLock { $0.early == nil ? $0.generation : nil }
    }

    /// A short callback on the input thread can interrupt a blocked main
    /// actor. Old observers and events from before the current turn lose.
    func interrupt(_ token: UInt64, at input: Double) -> Stop? {
        state.withLock { s in
            let now = Ledger.now
            guard s.task != nil, token == s.generation, s.since <= input, input <= now else { return nil }
            let stop = Stop(input:input,frozen:now,physical:true,generation:token)
            s.task = nil
            s.generation += 1
            s.early = stop
            return stop
        }
    }

    func pending(_ stop: Stop) -> Bool {
        state.withLock { $0.early == stop }
    }

    /// Consume the earlier physical stop exactly once or stop synchronously.
    func stop(input: Double?) -> Stop {
        let received = Ledger.now
        return state.withLock { s in
            if let first = s.early {
                s.early = nil
                return first
            }
            let now = Ledger.now
            let valid = input.flatMap { s.since <= $0 && $0 <= now ? $0 : nil }
            let stop = Stop(input:valid ?? received,frozen:now,physical:valid != nil,generation:s.generation)
            s.task = nil
            s.generation += 1
            return stop
        }
    }

    @discardableResult func freeze() -> Double {
        state.withLock {
            $0.task = nil
            $0.early = nil
            $0.generation += 1
            // Retain the old owner until it releases any physical key or button.
            return Ledger.now
        }
    }

    func open(_ p: ControlPermit, at virtual: Double? = nil) -> Owner? {
        state.withLock { s in
            let time = virtual ?? Ledger.now
            guard s.active == nil, s.task == p.taskId, s.revision == p.instrRev, p.epoch != 0,
                  s.epoch == nil || s.epoch == p.epoch, s.lastCorrelation < p.corrId,
                  Double(p.issuedAt) <= time, time < Double(p.expiresAt) else { return nil }
            let owner = Owner(generation:s.generation, correlation:p.corrId, expires:p.expiresAt)
            s.active = owner
            s.epoch = p.epoch
            s.lastCorrelation = p.corrId
            s.number = 0
            s.previous = time
            return owner
        }
    }

    func claim(_ owner: Owner, _ way: DeliveryWay, _ phase: Phase, at virtual: Double? = nil) -> Mark? {
        state.withLock { s in
            guard s.active == owner else { return nil }
            let time = virtual ?? Ledger.now
            if case let .up(pair) = phase {
                guard s.held?.way == way, s.held?.number == pair else { return nil }
                s.held = nil
            } else {
                guard owner.generation == s.generation, time >= s.previous, time < Double(owner.expires) else { return nil }
                switch phase {
                case .single: guard way != .key, way != .click, s.held == nil else { return nil }
                case .down: guard way.paired, s.held == nil else { return nil }
                case .more(let pair): guard s.held?.way == way, s.held?.number == pair else { return nil }
                case .up: return nil
                }
            }
            s.number += 1
            s.previous = time
            let mark = Mark(number:s.number,claimTime:time,way:way,phase:phase)
            if case .down = phase { s.held = mark }
            return mark
        }
    }

    func close(_ owner: Owner) -> Bool {
        state.withLock {
            guard $0.active == owner, $0.held == nil else { return false }
            $0.active = nil
            return true
        }
    }
}

/// A single claimed action, scoped to its executing task. Each chunk, repeat,
/// animation write and fallback gets its own live check and local claim.
@MainActor
final class Delivery {
    @TaskLocal private static var active: Delivery?
    private let gate: DeliveryGate
    private let permit: ControlPermit
    private let check: @MainActor (DeliveryWay) -> Bool
    private var owner: DeliveryGate.Owner?
    private var held: (DeliveryGate.Mark, @MainActor () -> Void)?
    private(set) var submitted = false
    private(set) var blocked = false

    init(gate: DeliveryGate, permit: ControlPermit, check: @escaping @MainActor (DeliveryWay) -> Bool) {
        self.gate = gate
        self.permit = permit
        self.check = check
    }

    func run<T: Sendable>(_ operation: @MainActor () async throws -> T) async throws -> T {
        guard !Task.isCancelled, owner == nil, let token = gate.open(permit) else { throw CancellationError() }
        owner = token
        defer {
            if let (down, _) = held { release(down) }
            _ = gate.close(token)
            owner = nil
        }
        return try await Self.$active.withValue(self, operation: operation)
    }

    private func reserve(_ way: DeliveryWay, _ phase: DeliveryGate.Phase) throws -> DeliveryGate.Mark {
        guard let owner, !blocked, !Task.isCancelled, check(way), !Task.isCancelled,
              let mark = gate.claim(owner,way,phase) else {
            blocked = true
            if Task.isCancelled { throw CancellationError() }
            throw AX.Failure.changed
        }
        submitted = true
        return mark
    }

    @discardableResult static func post<T>(_ way: DeliveryWay, _ call: () throws -> T) throws -> T {
        guard let active else { throw CancellationError() }
        let mark = try active.reserve(way,.single)
        let at = Ledger.now
        defer { DeliveryTrace.record(mark, at) }
        return try call()
    }

    static func open(_ call: @MainActor () async throws -> Void) async throws {
        guard let active else { throw CancellationError() }
        let mark = try active.reserve(.open,.single)
        let at = Ledger.now
        defer { DeliveryTrace.record(mark, at) }
        try await call()
    }

    @MainActor struct Stroke {
        fileprivate let work: Delivery
        fileprivate let down: DeliveryGate.Mark
        func more(_ call: () -> Void) throws {
            let mark = try work.reserve(down.way,.more(down.number))
            let at = Ledger.now
            call()
            DeliveryTrace.record(mark, at)
        }
        func release() { work.release(down) }
    }

    static func press(_ way: DeliveryWay, down: () -> Void, up: @escaping @MainActor () -> Void) throws -> Stroke {
        guard let active else { throw CancellationError() }
        let mark = try active.reserve(way,.down)
        active.held = (mark,up)
        let at = Ledger.now
        down()
        DeliveryTrace.record(mark, at)
        return Stroke(work:active,down:mark)
    }

    private func release(_ down: DeliveryGate.Mark) {
        guard let owner, let (pending, up) = held, pending.number == down.number,
              let mark = gate.claim(owner,down.way,.up(down.number)) else { return }
        held = nil
        let at = Ledger.now
        up()
        DeliveryTrace.record(mark, at)
    }
}
