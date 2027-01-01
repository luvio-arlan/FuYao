import Foundation
import XCTest
@testable import FuYaoKit

@MainActor
final class DeliveryTests: XCTestCase {
    private func permit(rev: UInt64 = 1, corr: UInt64 = 1, hold: UInt64 = 5000) -> ControlPermit {
        .init(taskId:"task", instrRev:rev, epoch:rev+1, actionId:"a", corrId:corr, payloadHash:"bound",
              issuedAt:100, expiresAt:3100+hold, anchor:nil)
    }

    func testPhysicalStopInvalidatesOutboundWorkBeforeMainActorHandling() async throws {
        let gate = DeliveryGate()
        // Voice previews can precede the first task.
        let initial = try XCTUnwrap(gate.sharingGeneration())
        gate.arm("task",revision:1)
        let token = try XCTUnwrap(gate.monitor())
        XCTAssertNotEqual(gate.sharingGeneration(),initial)
        XCTAssertEqual(gate.sharingGeneration(),token)
        let stop = try XCTUnwrap(gate.interrupt(token,at:Ledger.now))
        XCTAssertTrue(gate.pending(stop))
        XCTAssertNil(gate.sharingGeneration())
        XCTAssertNil(gate.monitor())
        XCTAssertEqual(gate.stop(input:nil),stop)
        XCTAssertNotEqual(gate.sharingGeneration(),token)
        gate.arm("task",revision:1)
        XCTAssertNotEqual(gate.monitor(),token)
        XCTAssertNotNil(gate.sharingGeneration())
    }

    func testAllCutsOfLongPressAndDragReleaseExactlyOnce() async throws {
        var cuts = 0
        for way in [DeliveryWay.key,.click,.drag] {
            for hold in [3000,5000] {
                let times = Array(stride(from: 100, to: 100+hold, by: way == .drag ? 14 : 60))
                for cut in 0...times.count {
                    let line = DeliveryGate()
                    line.arm("task", revision:1)
                    let owner = try XCTUnwrap(line.open(permit(hold:UInt64(hold)), at:100))
                    var pressed: UInt64?
                    var posts = 0
                    for (i,time) in times.enumerated() {
                        if i == cut { line.freeze() }
                        let phase: DeliveryGate.Phase = pressed.map { .more($0) } ?? .down
                        let mark = line.claim(owner,way,phase,at:Double(time))
                        if let mark {
                            if i == 0 { pressed = mark.number }
                            posts += 1
                        }
                    }
                    line.freeze()
                    XCTAssertEqual(posts,cut)
                    XCTAssertNil(line.claim(owner,way,.single,at:9000))
                    let up = DeliveryGate.Phase.up(pressed ?? 0)
                    XCTAssertEqual(line.claim(owner,way,up,at:9000) != nil, cut > 0)
                    XCTAssertNil(line.claim(owner,way,up,at:9001))
                    XCTAssertTrue(line.close(owner))
                    cuts += 1
                }
            }
        }
        XCTAssertGreaterThan(cuts,800)
    }

    func testReleaseBelongsToOnePairAndCannotBecomeNewWork() async throws {
        let line = DeliveryGate()
        line.arm("task", revision:1)
        let owner = try XCTUnwrap(line.open(permit(),at:100))
        XCTAssertNil(line.open(permit(corr:2),at:110))
        XCTAssertNil(line.claim(owner,.open,.down,at:110))
        let down = try XCTUnwrap(line.claim(owner,.click,.down,at:120))
        XCTAssertNil(line.claim(owner,.key,.up(down.number),at:130))
        XCTAssertNil(line.claim(owner,.click,.up(down.number+1),at:131))
        XCTAssertNil(line.claim(owner,.click,.down,at:132))
        XCTAssertNil(line.claim(owner,.axSet,.single,at:133))
        XCTAssertFalse(line.close(owner))
        XCTAssertNotNil(line.claim(owner,.click,.up(down.number),at:134))
        let second = try XCTUnwrap(line.claim(owner,.click,.down,at:135))
        XCTAssertNil(line.claim(owner,.click,.up(down.number),at:136))
        line.arm("task", revision:2)
        XCTAssertNil(line.claim(owner,.click,.more(second.number),at:137))
        XCTAssertNil(line.open(permit(rev:2),at:137))
        XCTAssertNotNil(line.claim(owner,.click,.up(second.number),at:138))
        XCTAssertTrue(line.close(owner))
        XCTAssertNil(line.open(permit(),at:140))
        let next = try XCTUnwrap(line.open(permit(rev:2),at:141))
        XCTAssertNil(line.claim(owner,.axAction,.single,at:142))
        XCTAssertNotNil(line.claim(next,.axAction,.single,at:142))
        XCTAssertNil(line.claim(next,.axAction,.single,at:141))
        XCTAssertNil(line.claim(next,.axAction,.single,at:8100))
        XCTAssertTrue(line.close(next))
        XCTAssertNil(line.open(permit(rev:2),at:8101))
    }

    func testChangingAuthorityWhilePreparingBlocksTheNextPost() async throws {
        let gate = DeliveryGate()
        var sent: [String] = []
        gate.arm("task",revision:1)
        let work = Delivery(gate:gate,permit:livePermit()) { _ in gate.freeze(); return true }
        do {
            try await work.run {
                try Delivery.post(.axSet) { sent.append("set") }
            }
            XCTFail("claim lost its turn during validation")
        } catch {}
        XCTAssertTrue(sent.isEmpty)
        XCTAssertThrowsError(try Delivery.post(.save) { sent.append("orphan") })
        XCTAssertTrue(sent.isEmpty)
    }

    func testCancelDuringPressAllowsOnlyThePairedRelease() async throws {
        var sent: [String] = []
        let gate = DeliveryGate()
        gate.arm("task",revision:1)
        let work = Delivery(gate:gate,permit:livePermit()) { _ in true }
        let child = Task { @MainActor in
            try await work.run {
                let held = try Delivery.press(.key, down:{ sent.append("down") }, up:{ sent.append("up") })
                defer { held.release() }
                withUnsafeCurrentTask { $0?.cancel() }
                XCTAssertThrowsError(try held.more { sent.append("repeat") })
                held.release()
                XCTAssertThrowsError(try Delivery.post(.axSet) { sent.append("front") })
            }
        }
        _ = await child.result
        XCTAssertEqual(sent,["down","up"])
    }

    func testRevokeDoesNotWaitForThePlatformAndCannotLeakToNextTask() async throws {
        let gate = DeliveryGate()
        gate.arm("task", revision:1)
        let work = Delivery(gate:gate,permit:livePermit()) { _ in true }
        var calls = 0
        try await work.run {
            try Delivery.post(.axAction) {
                // Simulates a stop notification inside a synchronous AX call.
                // It would deadlock if the claim lock covered the platform call.
                gate.freeze()
                calls += 1
            }
            XCTAssertThrowsError(try Delivery.post(.axAction) { calls += 1 })
        }
        XCTAssertEqual(calls,1)
        XCTAssertThrowsError(try Delivery.post(.save) { calls += 1 })
        XCTAssertEqual(calls,1)
    }

    private func livePermit() -> ControlPermit {
        let now = UInt64(Ledger.now)
        return .init(taskId:"task",instrRev:1,epoch:2,actionId:"a",corrId:7,payloadHash:"bound",
                     issuedAt:now, expiresAt:now+5000,anchor:nil)
    }
}

extension DeliveryTests {
    func testWorkerInterruptionKeepsTheFirstTimeAndCannotCancelANewerTurn() async throws {
        let gate = DeliveryGate()
        gate.arm("task",revision:1)
        let token = try XCTUnwrap(gate.monitor())
        let now = Ledger.now
        let owner = try XCTUnwrap(gate.open(livePermit()))
        XCTAssertNil(gate.interrupt(token,at:now-500))
        let down = try XCTUnwrap(gate.claim(owner,.key,.down))
        let cut = await Task.detached { gate.interrupt(token,at:Ledger.now) }.value
        let first = try XCTUnwrap(cut)
        XCTAssertTrue(gate.pending(first))
        XCTAssertGreaterThanOrEqual(first.frozen,first.input)
        XCTAssertNil(gate.interrupt(token,at:Ledger.now))
        XCTAssertNil(gate.claim(owner,.key,.more(down.number)))
        XCTAssertNotNil(gate.claim(owner,.key,.up(down.number)))
        XCTAssertTrue(gate.close(owner))
        let saved = gate.stop(input:nil)
        XCTAssertEqual(saved,first)
        XCTAssertFalse(gate.pending(first))
        gate.arm("task",revision:2)
        XCTAssertNil(gate.interrupt(token,at:Ledger.now))
        XCTAssertNotNil(gate.monitor())
    }
}

extension DeliveryTests {
    func testFreezeAndClaimHaveOnlyOneOrderAcrossThreads() async throws {
        let count = ProcessInfo.processInfo.environment["FUYAO_MEASURE_CONTROL"] == "1" ? 20000 : 200
        let gate = DeliveryGate()
        var before = 0
        for index in 0..<count {
            let p = livePermit()
            gate.arm("task",revision:1)
            let original = try XCTUnwrap(gate.open(p))
            let contender = Task.detached { gate.claim(original,.axSet,.single) }
            if index.isMultiple(of:2) { await Task.yield() }
            let stop = gate.freeze()
            if let mark = await contender.value {
                before += 1
                XCTAssertLessThanOrEqual(mark.claimTime,stop)
            }
            XCTAssertNil(gate.claim(original,.axSet,.single))
            XCTAssertTrue(gate.close(original))
        }
        if count > 200 {
            print("Control line: \(count) races, \(before) earlier claims, \(count-before) rejected")
        }
    }

    func testUnpairedCallsAndOverlappingWritersAreRejected() async throws {
        let gate = DeliveryGate()
        gate.arm("task",revision:1)
        let p = livePermit()
        let first = try XCTUnwrap(gate.open(p))
        XCTAssertNil(gate.claim(first,.key,.single))
        XCTAssertNil(gate.claim(first,.click,.single))
        XCTAssertTrue(gate.close(first))
        XCTAssertNil(gate.open(p))
        let t = try XCTUnwrap(gate.monitor())
        let stop = try XCTUnwrap(gate.interrupt(t,at:Ledger.now))
        gate.freeze()
        XCTAssertFalse(gate.pending(stop))
    }
}
