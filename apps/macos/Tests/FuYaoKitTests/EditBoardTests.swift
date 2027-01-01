import Foundation
import XCTest
@testable import FuYaoKit

@MainActor final class EditBoardTests: XCTestCase {
    private func board(roles: [ShotRole] = [.opening, .detail, .closing]) async throws -> EditBoard {
        var rgb = Data()
        for gray: UInt8 in [92,188,77,165,85,197,97] {
            rgb.append(Data(repeating: gray, count: 16 * 16 * 3 * 20))
        }
        let film = try ShotFilm(rgb: rgb, width: 16, height: 16, fps: 10)
        return try EditBoard(map: await ShotReaders.read(film, workers: 2), length: 10, roles: roles)
    }

    func testReplaceAndLockEndingOnlyThenUndoWithoutResurrectingOldEdits() async throws {
        var edit = try await board()
        let first = edit.draft, a = edit.revision
        let id = first.ids.last == 130 ? 129 : 130
        try edit.apply(.pin(slot: 2, id: id), at: a)
        let second = edit.draft, b = edit.revision
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(second.ids, Array(first.ids.prefix(2)) + [id])
        XCTAssertEqual(second.locked, [2:id])
        XCTAssertTrue(edit.canUndo)
        XCTAssertFalse(edit.canRedo)
        try edit.apply(.undo, at: b)
        XCTAssertEqual(edit.draft, first)
        XCTAssertTrue(edit.canRedo)
        XCTAssertNotEqual(edit.revision, a)
        XCTAssertThrowsError(try edit.apply(.pin(slot: 1, id: 42), at: a))
        XCTAssertEqual(edit.draft, first)
        try edit.apply(.redo, at: edit.revision)
        XCTAssertEqual(edit.draft, second)
        XCTAssertNotEqual(edit.revision, b)
        XCTAssertFalse(edit.canRedo)
    }

    func testOmitRejectsTheEntireShotAndUndoBranchDropsFuture() async throws {
        var edit = try await board()
        let before = edit.draft
        let motif = before.ids[1] / 20
        try edit.apply(.omit(slot: 1), at: edit.revision)
        XCTAssertEqual(edit.draft.omitted, [motif])
        XCTAssertFalse(edit.draft.ids.contains { $0 / 20 == motif })
        XCTAssertEqual(edit.draft.ids.first, before.ids.first)
        XCTAssertEqual(edit.draft.ids.last, before.ids.last)
        try edit.apply(.undo, at: edit.revision)
        XCTAssertEqual(edit.draft, before)
        try edit.apply(.pin(slot: 0, id: before.ids[0]), at: edit.revision)
        XCTAssertFalse(edit.canRedo)
        XCTAssertThrowsError(try edit.apply(.redo, at: edit.revision))
        try edit.apply(.unlock(slot: 0), at: edit.revision)
        XCTAssertTrue(edit.draft.locked.isEmpty)
        XCTAssertEqual(edit.draft, before)
    }

    func testImpossibleOrConflictingChangesLeaveDraftHistoryAndVersionUntouched() async throws {
        var edit = try await board()
        try edit.apply(.pin(slot: 0, id: 1), at: edit.revision)
        let draft = edit.draft, current = edit.revision
        let invalid: [EditBoard.Change] = [.pin(slot: 0, id: 3), .pin(slot: 0, id: 1),
            .pin(slot: 1, id: 3), .pin(slot: 2, id: 119), .pin(slot: 2, id: Int.max),
            .pin(slot: -1, id: 0), .omit(slot: 0), .omit(slot: 3), .unlock(slot: 2), .redo]
        for change in invalid {
            XCTAssertThrowsError(try edit.apply(change, at: current), "\(change)")
            XCTAssertEqual(edit.draft, draft)
            XCTAssertEqual(edit.revision, current)
            XCTAssertFalse(edit.canRedo)
        }
        try edit.apply(.undo, at: current)
        XCTAssertFalse(edit.canUndo)
    }

    func testOneRemainingTimelineCannotDropAnotherShot() async throws {
        var edit = try await board(roles: Array(repeating: .detail, count: 7))
        let receipt = try edit.timeline()
        XCTAssertEqual(receipt.frames, 140)
        XCTAssertEqual(receipt.fps, 10)
        XCTAssertEqual(receipt.clips.map(\.motif), Array(0..<7))
        XCTAssertEqual(receipt.clips.map { $0.end - $0.start }, Array(repeating: 10, count: 7))
        XCTAssertThrowsError(try edit.apply(.omit(slot: 3), at: edit.revision))
        XCTAssertEqual(try edit.timeline(), receipt)
        XCTAssertFalse(edit.canUndo)
    }

    func testUndoIsBoundedAndEverySuccessfulMutationGetsANewVersion() async throws {
        var edit = try await board()
        var revisions: Set<UUID> = [edit.revision]
        for _ in 0..<50 {
            try edit.apply(.pin(slot: 1, id: edit.draft.ids[1]), at: edit.revision)
            XCTAssertTrue(revisions.insert(edit.revision).inserted)
            try edit.apply(.unlock(slot: 1), at: edit.revision)
            XCTAssertTrue(revisions.insert(edit.revision).inserted)
        }
        var undos = 0
        while edit.canUndo {
            try edit.apply(.undo, at: edit.revision)
            XCTAssertTrue(revisions.insert(edit.revision).inserted)
            undos += 1
        }
        XCTAssertEqual(undos, 64)
        for _ in 0..<64 { try edit.apply(.redo, at: edit.revision) }
        XCTAssertFalse(edit.canRedo)
        XCTAssertTrue(edit.draft.locked.isEmpty)
    }
}
