import AppKit
import XCTest
@testable import FuYaoKit

@MainActor
final class InterruptionTests: XCTestCase {
    #if DEBUG || FUYAO_DEV
    private func board() async throws -> (TaskEngine, Rehearsal) {
        try requireTestDesktop()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let e = TaskEngine(support: nil)
        let r = Rehearsal()
        r.take(e)
        addTeardownBlock { @MainActor in r.close(); AX.rehearsing = false }
        for _ in 0..<50 {
            if await Scan.capture(getpid()).elements.contains(where: { $0.label == "标题" }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return (e, r)
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }

    func testStopDuringPointerFlightPreventsClick() async throws {
        let (e, r) = try await board()
        var inFlight = false
        e.actuator.onCue = { _ in inFlight = true; return 0.24 }
        e.submit("点击存草稿")
        await until { inFlight }
        let t = Ledger.now
        e.stop()
        await until { !e.busy }
        XCTAssertLessThan(Ledger.now - t, 120)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(r.status.stringValue, "草稿")
        XCTAssertEqual(e.steps.first?.status, .stopped)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "platform_accepted" })
    }

    func testNewInstructionReplacesAPendingKeystroke() async throws {
        let (e, r) = try await board()
        var inFlight = false
        e.actuator.onCue = { _ in inFlight = true; return 0.2 }
        e.submit("输入旧内容")
        await until { inFlight }
        e.submit("输入新内容")
        await until { !e.busy }
        XCTAssertEqual(r.heading.stringValue, "新内容")
        XCTAssertEqual(e.steps.map(\.status), [.stopped, .verified])
    }

    func testSwitchingFieldsDuringFlightDoesNotType() async throws {
        let (e, r) = try await board()
        var inFlight = false
        e.actuator.onCue = { _ in inFlight = true; return 0.15 }
        e.submit("输入不该写进去")
        await until { inFlight }
        r.window.makeFirstResponder(r.body)
        await until { !e.busy }
        XCTAssertEqual(r.heading.stringValue, "")
        XCTAssertEqual(r.body.string, "")
        XCTAssertNotEqual(e.steps.last?.status, .verified)
    }

    func testUndoNeverDestroysALaterManualEdit() async throws {
        let (e, r) = try await board()
        e.submit("输入扶摇写的")
        await until { !e.busy }
        XCTAssertTrue(e.steps.last?.undoable == true)
        r.heading.stringValue = "用户后来写的"
        e.undo()
        await until { !e.busy }
        XCTAssertEqual(r.heading.stringValue, "用户后来写的")
        XCTAssertNotEqual(e.steps.last?.status, .verified)
    }

    func testDirectSubmitRequiresConsentAndRechecksTheContent() async throws {
        let (e, r) = try await board()
        r.heading.stringValue = "上午"
        e.submit("点击发送")
        await until { e.confirmation != nil || !e.busy }
        XCTAssertNotNil(e.confirmation)
        r.heading.stringValue = "下午"
        e.answer(true)
        await until { !e.busy }
        XCTAssertEqual(r.sent, 0)
        XCTAssertFalse(e.steps.contains { $0.status == .verified })
    }
    #endif
}
