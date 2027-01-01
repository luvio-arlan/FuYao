import Foundation
import XCTest
@testable import EditCore

@MainActor final class EditSessionTests: XCTestCase {
    private func source() throws -> ShotFilm {
        var data = Data()
        for gray: UInt8 in [28,192,61,185,53,141,79,229,113] {
            data.append(Data(repeating: gray, count: 96 * 16 * 16 * 3))
        }
        return try ShotFilm(rgb: data, width: 16, height: 16, fps: 24)
    }

    func testStopAtFirstMiddleAndFinalReceiptCannotPublish() async throws {
        let film = try source()
        for threshold in [1, 432, 864] {
            let session = EditSession()
            var delivered = 0
            do {
                _ = try await session.prepare(film, length: 48) { event in
                    delivered = event.completed
                    if delivered >= threshold { session.stop() }
                }
                XCTFail("must not publish after stopping")
            } catch is CancellationError {}
            XCTAssertEqual(delivered, ((threshold + 15) / 16) * 16)
            XCTAssertNil(session.timeline)
            XCTAssertFalse(session.busy)
        }
    }

    func testStopDuringReanalysisDoesNotEraseAnotherRunOrRestoreAFormerDraft() async throws {
        let first = try source(), second = try source()
        let session = EditSession()
        let original = try await session.prepare(first, length: 48)
        let export = try session.beginExport(at: original.revision)
        let ready = AsyncStream<Void>.makeStream()
        var hold: CheckedContinuation<Void, Never>?
        let old = Task {
            try await session.prepare(first, length: 48) { event in
                if event.completed == 16 {
                    await withCheckedContinuation { continuation in
                        hold = continuation
                        ready.continuation.yield(())
                    }
                }
            }
        }
        for await _ in ready.stream { break }
        defer { hold?.resume() }
        let live = try await session.prepare(second, length: 48)
        hold?.resume()
        hold = nil
        do { _ = try await old.value; XCTFail("old source was published") }
        catch is CancellationError {}
        XCTAssertEqual(session.timeline, live)
        XCTAssertEqual(live.source, second.id)
        XCTAssertThrowsError(try session.finishExport(export) { XCTFail("stale file publication") })
        do { _ = try await session.change(.omit(slot: 2), at: original.revision); XCTFail("stale mutation") }
        catch EditBoard.Issue.stale {}
        XCTAssertEqual(session.timeline, live)
    }

    func testExportReservationIsSingleUseAndInvalidatedByUndoOrTakeover() async throws {
        let session = EditSession()
        let clip = try await session.prepare(source(), length: 48)
        let once = try session.beginExport(at: clip.revision)
        XCTAssertThrowsError(try session.beginExport(at: clip.revision))
        var calls = 0
        try session.finishExport(once) { calls += 1 }
        XCTAssertThrowsError(try session.finishExport(once) { calls += 1 })
        let stopped = try session.beginExport(at: clip.revision)
        session.stop()
        XCTAssertThrowsError(try session.finishExport(stopped) { calls += 1 })
        let late = try session.beginExport(at: clip.revision)
        let pin = try await session.change(.pin(slot: 2, id: clip.clips[2].start), at: clip.revision)
        let restored = try await session.change(.undo, at: pin.revision)
        XCTAssertEqual(restored.clips, clip.clips)
        XCTAssertNotEqual(restored.revision, clip.revision)
        XCTAssertThrowsError(try session.finishExport(late) { calls += 1 })
        let rejected = try session.beginExport(at: restored.revision)
        XCTAssertThrowsError(try session.finishExport(rejected) { throw EditBoard.Issue.invalid })
        XCTAssertThrowsError(try session.finishExport(rejected) { calls += 1 })
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(session.timeline, restored)
    }

    func testCallerCancellationEvenOnLastFrameDiscardsTheResult() async throws {
        let session = EditSession(), film = try source()
        let task = Task {
            try await session.prepare(film, length: 48) { event in
                if event.completed == event.total { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("cancelled computation") } catch is CancellationError {}
        XCTAssertNil(session.timeline)
        XCTAssertFalse(session.busy)
    }
}
