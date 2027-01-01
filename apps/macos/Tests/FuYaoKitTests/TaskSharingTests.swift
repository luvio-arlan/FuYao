import XCTest
@testable import FuYaoKit

@MainActor
final class TaskSharingTests: XCTestCase {
    private func run(_ e: TaskEngine) {
        e.begin("test", source: "keyboard")
    }

    private func card(files: [String] = []) -> TaskEngine.Consent {
        .init(model: "demo", name: "Demo", host: "model.invalid", screen: true, image: false,
              notes: false, windows: [], files: files, masked: [], canAskWithoutContext: false)
    }

    private func waitForCard(_ engine: TaskEngine) async throws -> TaskEngine.Consent {
        for _ in 0..<200 where engine.consent == nil { try await Task.sleep(for: .milliseconds(5)) }
        return try XCTUnwrap(engine.consent)
    }

    func testIdenticalPromptsNeverShareOneClickOrOneCancellation() async throws {
        let e = TaskEngine(support: nil)
        run(e)
        defer { e.stop() }
        let first = Task { try await e.requestConsent(card()) }
        let old = try await waitForCard(e)
        e.reply(.once, to: old.id)
        let answer = try await first.value
        XCTAssertEqual(answer, .once)
        let next = Task { try await e.requestConsent(card()) }
        let current = try await waitForCard(e)
        XCTAssertNotEqual(old.id, current.id)
        for value in [TaskEngine.ConsentAnswer.always, .no, .once, .wordsOnly] {
            e.reply(value, to: old.id)
            XCTAssertEqual(e.consent, current)
        }
        e.reply(.wordsOnly, to: current.id)
        XCTAssertEqual(e.consent, current, "No such choice was displayed")
        e.reply(.once, to: current.id)
        let second = try await next.value
        XCTAssertEqual(second, .once)
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testCancellingAWaitReleasesTheCardAndFilesCannotGetStandingConsent() async throws {
        let e = TaskEngine(support: nil)
        run(e)
        defer { e.stop() }
        let first = Task { try await e.requestConsent(card()) }
        let old = try await waitForCard(e)
        do {
            _ = try await e.requestConsent(card())
            XCTFail("A second waiter replaced the first")
        } catch is CancellationError {}
        XCTAssertEqual(e.consent, old)
        first.cancel()
        for _ in 0..<200 where e.consent != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(e.consent)
        e.reply(.no, to: old.id)
        do {
            _ = try await first.value
            XCTFail("A cancelled waiter received a decision")
        } catch is CancellationError {}
        let next = Task { try await e.requestConsent(card(files: ["quote.txt"])) }
        let current = try await waitForCard(e)
        e.reply(.always, to: current.id)
        let answer = try await next.value
        XCTAssertEqual(answer, .once)
        XCTAssertNil(e.consent)
        XCTAssertNil(e.consentReply)
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testConfirmationsAreBoundToEachPresentationAndItsVisibleItems() {
        let e = TaskEngine(support: nil)
        run(e)
        defer { e.stop() }
        func prompt() -> TaskEngine.Confirmation {
            .init(title: "Send?", detail: "Review", items: ["A"], action: "Send",
                  core: .init(actionId: "same", hash: "same", reason: "confirm"))
        }
        let old = prompt(), current = prompt()
        e.confirmation = current
        e.answer(true, to: old)
        XCTAssertEqual(e.confirmation, current)
        e.show(["B"], for: "same")
        e.answer(false, to: current)
        XCTAssertEqual(e.confirmation?.items, ["B"])
    }

    func testReceiptIsSingleUseAndExpiresOnStopResetAndNewRequest() throws {
        for i in 0...5 {
            let e = TaskEngine(support: nil)
            run(e)
            let ticket = TaskEngine.Transmission(e, .model, provider: "responses", policy: .session)
            switch i {
            case 0:
                try ticket.dispatch(e, bytes: 42)
                XCTAssertEqual(e.egressBytes, 42)
            case 1: e.stop()
            case 2: e.reset()
            case 3: run(e)
            case 4: e.rev += 1
            default: e.takeOver()
            }
            XCTAssertThrowsError(try ticket.dispatch(e, bytes: 90))
            XCTAssertEqual(e.egressBytes, i == 0 ? 42 : 0)
            XCTAssertEqual(e.ledger.events.filter { $0.name == "egress" }.count, i == 0 ? 1 : 0)
        }
    }

    func testPendingPhysicalTakeoverBlocksNewAndExistingTransmissions() throws {
        let e = TaskEngine(support:nil)
        run(e)
        let before = TaskEngine.Transmission(e,.model,provider:"fixture",policy:.session)
        let monitor = try XCTUnwrap(e.deliveryGate.monitor())
        let stop = try XCTUnwrap(e.deliveryGate.interrupt(monitor,at:Ledger.now))
        let during = TaskEngine.Transmission(e,.model,provider:"fixture",policy:.session)
        XCTAssertThrowsError(try before.dispatch(e,bytes:10))
        XCTAssertThrowsError(try during.dispatch(e,bytes:10))
        XCTAssertEqual(e.deliveryGate.stop(input:nil),stop)
        e.deliveryGate.arm(try XCTUnwrap(e.taskId),revision:e.rev)
        XCTAssertThrowsError(try before.dispatch(e,bytes:10))
        XCTAssertThrowsError(try during.dispatch(e,bytes:10))
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "egress" })
    }

    func testOnlyTheCoreCanAuthorizeAnExternalModelBody() throws {
        let e = TaskEngine(support: nil)
        run(e)
        let native = ModelProfile.native
        let cloud = try XCTUnwrap(ModelProfile.presets.first { $0.id == "openai" })
        XCTAssertNil(try e.modelTransmission(native, request: ["authorization":"local"]))
        XCTAssertThrowsError(try e.modelTransmission(native, request: ["authorization":"session"]))
        for bad in ["", "local", "search", "speech", "untrusted"] {
            XCTAssertThrowsError(try e.modelTransmission(cloud, request: ["authorization":bad]))
        }
        XCTAssertTrue(e.ledger.events.filter { $0.name == "consent" }.isEmpty)
        let ticket = try XCTUnwrap(e.modelTransmission(cloud, request: ["authorization":"session"]))
        XCTAssertEqual(e.egressBytes, 0)
        try ticket.dispatch(e, bytes: 64)
        XCTAssertEqual(e.egressBytes, 64)
        XCTAssertEqual(e.ledger.events.suffix(2).map(\.name), ["consent", "egress"])
    }

    func testExternalSearchCannotStartUnapprovedOrRetryAnOldDecision() async throws {
        let e = TaskEngine(support: nil)
        run(e)
        let text = "无障碍 C++"
        var client = try SearchClient(.init(), query: text)
        do {
            _ = try await client.search { _ in
                XCTFail("Unapproved request")
                throw URLError(.unsupportedURL)
            }
            XCTFail("No consent")
        } catch is CancellationError {}
        XCTAssertEqual(e.egressBytes, 0)
        let ticket = TaskEngine.Transmission(e, .search, provider: "wikipedia", policy: .search)
        client.beforeDispatch = { try ticket.dispatch(e, bytes: $0) }
        let results = try await client.search { request in
            XCTAssertTrue(request.url?.host() == "zh.wikipedia.org")
            return (Data(#"{"query":{"pages":[]}}"#.utf8), 200)
        }
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(e.egressBytes, text.utf8.count)
        do {
            _ = try await client.search { _ in
                XCTFail("Replay")
                throw URLError(.unsupportedURL)
            }
            XCTFail("Accepted a stale authorization")
        } catch is CancellationError {}
        XCTAssertEqual(e.egressBytes, text.utf8.count)
    }

    func testLoopbackSearchDoesNotCountAsExternalOrForwardKeys() async throws {
        var options = SearchOptions()
        options.provider = .searxng
        var client = try SearchClient(options, query: "FuYao")
        client.beforeDispatch = { _ in XCTFail("Loopback requests stay local") }
        let hits = try await client.search { request in
            XCTAssertEqual(request.url?.host(), "127.0.0.1")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Subscription-Token"))
            return (Data(#"{"results":[]}"#.utf8), 200)
        }
        XCTAssertTrue(hits.isEmpty)
    }
}
