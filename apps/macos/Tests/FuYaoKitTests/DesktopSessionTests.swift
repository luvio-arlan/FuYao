import AppKit
import XCTest
@testable import FuYaoKit

@MainActor
final class DesktopSessionTests: XCTestCase {
    func testNoConsoleOrNoUserInterruptsTheSession() {
        XCTAssertTrue(DesktopSession.interrupted(nil))
        XCTAssertTrue(DesktopSession.interrupted([kCGSessionLoginDoneKey as String: false]))
        XCTAssertTrue(DesktopSession.interrupted([kCGSessionOnConsoleKey as String: false]))
        XCTAssertTrue(DesktopSession.interrupted(["CGSSessionScreenIsLocked": true]))
        XCTAssertFalse(DesktopSession.interrupted([kCGSessionOnConsoleKey as String: true, kCGSessionLoginDoneKey as String: true]))
    }

    func testSuspendCancelsAndDropsVoiceWindowAndVisualState() async {
        let e = TaskEngine(support: nil)
        e.begin("test", source: "keyboard")
        #if DEBUG || FUYAO_DEV
        e.poseVoice(0.25)
        #endif
        e.actuator.workingApp = .current
        e.numbers = [.init(id: 1, title: "Title", rect: .zero, field: true, visual: false)]
        e.seenShot = .init(elements: [.init(role: "AXTextField")])
        e.nextImage = Data([0x03])
        e.onScreen = ["Title"]
        let operation = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        e.pilot = operation
        e.suspendDesktop()
        XCTAssertFalse(e.micActive)
        XCTAssertNil(e.actuator.workingApp)
        XCTAssertTrue(operation.isCancelled)
        XCTAssertTrue(e.numbers.isEmpty)
        XCTAssertEqual(e.notice?.kind, .attention)
        XCTAssertNil(e.seenShot)
        XCTAssertNil(e.nextImage)
        XCTAssertTrue(e.onScreen.isEmpty)
        XCTAssertNil(e.confirmation)
        await operation.value
    }

    func testIdleAndRepeatedSleepNotificationsDoNotInventATask() {
        let e = TaskEngine(support: nil)
        e.begin("finished", source: "keyboard")
        e.talking = true
        e.conversationFiles = [URL(fileURLWithPath:"/fixture/past.xlsx"): "prior"]
        e.notice = nil
        e.suspendDesktop()
        XCTAssertNil(e.notice)
        XCTAssertFalse(e.talking)
        XCTAssertTrue(e.conversationFiles.isEmpty)
        e.numbers = [.init(id: 1, title: "Location", rect: .zero, field: true, visual: false)]
        e.suspendDesktop()
        let note = e.notice
        XCTAssertEqual(note?.kind,.attention)
        e.suspendDesktop()
        XCTAssertEqual(e.notice?.kind,.attention)
        XCTAssertEqual(e.notice?.text,note?.text)
    }

    func testLockCancelsARequestedValueAndInvalidatesItsTurn() async throws {
        let e = TaskEngine(support:nil)
        e.enter(.form)
        e.begin("请填写工号",source:"keyboard")
        let receipt = TaskEngine.Transmission(e,.model,provider:"fixture",policy:.session)
        let request = Task { try await e.requestLocalValue("工号填什么？") }
        for _ in 0..<50 where e.localReply == nil { await Task.yield() }
        XCTAssertNotNil(e.question)
        e.suspendDesktop()
        do { _ = try await request.value; XCTFail("value accepted after lock") }
        catch is CancellationError {}
        XCTAssertNil(e.question)
        XCTAssertNil(e.localReply)
        XCTAssertThrowsError(try receipt.dispatch(e, bytes: 1))
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertEqual(e.notice?.kind,.attention)
    }

    func testLockedDesktopDoesNotScanOrBindAnApplicationAsAWindow() async throws {
        guard DesktopSession.unavailable else {
            XCTAssertFalse(DesktopSession.interrupted(["CGSSessionScreenIsLocked": false]))
            return
        }
        let shot = await Scan.capture(getpid())
        XCTAssertNil(shot.windowRef)
        XCTAssertTrue(shot.partial)
        XCTAssertTrue(shot.elements.isEmpty)
        XCTAssertNil(AX.window(getpid()))
        let e = TaskEngine(support: nil)
        e.actuator.workingApp = .current
        e.submit("Show fields")
        await e.pilot?.value
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertTrue(e.numbers.isEmpty)
        XCTAssertEqual(e.notice?.text, AX.Failure.interrupted.localizedDescription)
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testWebShellWaitsButARealDocumentDoesNot() {
        var shell = Scan.Shot(elements: [.init(role: "AXWindow"), .init(role: "AXGroup"), .init(role: "AXStaticText")])
        XCTAssertTrue(shell.mayBeWaking)
        shell.elements.append(.init(role: "AXWebArea"))
        XCTAssertFalse(shell.mayBeWaking)
        shell.elements.removeLast()
        shell.elements.append(.init(role: "AXTextField", edit: true))
        XCTAssertFalse(shell.mayBeWaking)
        shell.elements.removeLast()
        shell.partial = true
        XCTAssertFalse(shell.mayBeWaking)
    }
}
