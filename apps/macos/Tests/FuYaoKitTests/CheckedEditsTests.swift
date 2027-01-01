import XCTest
@testable import FuYaoKit

@MainActor
final class CheckedEditsTests: XCTestCase {
    func testOnlyExplicitlyUnsupportedWritesAllowAnotherMethod() async throws {
        for replace in [true,false] {
            for known in [true,false] {
                for guarded in [true,false] {
                    for first in FieldWrite.Reply.allCases {
                        for second in FieldWrite.Reply.allCases {
                            var attempts = [FieldWrite.Method]()
                            let decision = FieldWrite.choose(replace:replace, wholeKnown:known, guarded:guarded) {
                                attempts.append($0)
                                return attempts.count == 1 ? first : second
                            }
                            let next = !guarded && !replace && known && first == .unsupported
                            let initial: FieldWrite.Method = replace ? .value : .insertion
                            XCTAssertEqual(attempts,next ? [initial,.value] : [initial])
                            switch next ? second : first {
                            case .accepted: XCTAssertEqual(decision,.observe(next ? .value : initial))
                            case .pending: XCTAssertEqual(decision,.pending)
                            case .denied: XCTAssertEqual(decision,.stop)
                            case .unsupported: XCTAssertEqual(decision,guarded ? .stop : .keys)
                            }
                        }
                    }
                }
            }
        }
    }

    func testReadbackWithoutSelectionRequiresAnExactInsertion() async throws {
        XCTAssertTrue(EditEvidence.inserted("ab",into:"a",result:"aba"))
        XCTAssertTrue(EditEvidence.inserted("\u{301}",into:"e",result:"e\u{301}"))
        XCTAssertFalse(EditEvidence.inserted("\u{212B}",into:"a",result:"a\u{C5}"))
        XCTAssertFalse(EditEvidence.inserted("b",into:"a\u{212B}",result:"a\u{C5}b"))
        let head = String(repeating:"ab_",count:10000)
        XCTAssertTrue(EditEvidence.inserted("ab",into:head+"a",result:head+"aba"))
        XCTAssertFalse(EditEvidence.inserted("ab",into:head+"a",result:head+"baa"))
        XCTAssertFalse(EditEvidence.inserted("",into:head,result:head))
        XCTAssertFalse(EditEvidence.inserted("ab",into:head,result:head+"abab"))
    }

    func testInsertionMatchesAnIndependentEnumerationOfOffsets() async throws {
        func words(_ length: Int) -> [String] {
            if length == 0 { return [""] }
            return words(length-1).flatMap { [$0+"a",$0+"b"] }
        }
        for n in 0...5 {
            for k in 1...3 {
                let candidates = words(n+k)
                for original in words(n) {
                    for patch in words(k) {
                        let possible = Set((0...n).map { String(original.prefix($0)) + patch + String(original.dropFirst($0)) })
                        for after in candidates {
                            XCTAssertEqual(EditEvidence.inserted(patch,into:original,result:after),possible.contains(after))
                        }
                    }
                }
            }
        }
    }

    func testNoFurtherWriteOnceAPreviousValueHasChanged() async throws {
        var values = ["", "", ""]
        let check = try await CheckedEdits.run([0, 1, 2], ready: { values[$0].isEmpty }, perform: { i in
            values[i] = "wanted"
            if i == 1 { values[0] = "edited by user" }
            return .verified(String(i))
        }, matches: { values[$0] == "wanted" })
        XCTAssertEqual(values, ["edited by user", "wanted", ""])
        XCTAssertEqual(check?.writes, ["0", "1"])
        XCTAssertEqual(check?.changed, [0])
    }

    func testLaterTargetChangingBeforeItsTurnAlsoStopsIntermediateWrites() async throws {
        var values = ["", "", ""]
        do {
            _ = try await CheckedEdits.run([0, 1, 2], ready: { values[$0].isEmpty }, perform: { i in
                values[i] = "wanted"
                if i == 0 { values[2] = "edited by user" }
                return .verified(String(i))
            }, matches: { values[$0] == "wanted" })
            XCTFail("Obsolete plan")
        } catch AX.Failure.changed {}
        XCTAssertEqual(values, ["wanted", "", "edited by user"])
    }

    func testLatePageChangeIsNeitherRewrittenNorReportedAsSuccess() async throws {
        var form = ["", "", "不覆盖"]
        let wanted = ["林青", "Jamie 🌊", "不覆盖"]
        let report = try await CheckedEdits.run([0, 1, 2], ready: { form[$0].isEmpty || $0 == 2 }, perform: { i in
            if form[i] == wanted[i] { return .unchanged }
            form[i] = wanted[i]
            if i == 1 { form[0] = "Reset" }
            return .verified(String(i))
        }, matches: { form[$0] == wanted[$0] })
        XCTAssertEqual(form, ["Reset", "Jamie 🌊", "不覆盖"])
        XCTAssertEqual(report?.writes, ["0", "1"])
        XCTAssertEqual(report?.changed, [0])
    }

    func testUndoRejectsEditedFirstFieldWithoutRestoringTheLastOne() async throws {
        var form = ["New text", "Hello"]
        let written = ["Title", "Hello"]
        do {
            _ = try await CheckedEdits.run([1, 0], ready: { form[$0] == written[$0] }, perform: {
                form[$0] = ""
                return .verified(String($0))
            }, matches: { form[$0] == "" })
            XCTFail("An edited field invalidates undo")
        } catch AX.Failure.changed {}
        XCTAssertEqual(form, ["New text", "Hello"])
    }

    func testChangingAnotherFieldDuringAJavascriptHandlerStopsTheNextWrite() async throws {
        var form = ["", ""]
        do {
            _ = try await CheckedEdits.run([0, 1], ready: { form[$0].isEmpty }, perform: { i in
                form[i] = "A"
                if i == 0 { form[1] = "From website" }
                return .verified(String(i))
            }, matches: { form[$0] == "A" })
            XCTFail("Overwrote the site's edit")
        } catch AX.Failure.changed {}
        XCTAssertEqual(form, ["A", "From website"])
    }

    func testReverseUndoAndAStoppedOperationNeverRetry() async throws {
        var order = [Int]()
        let restored = try await CheckedEdits.run([2, 1, 0], ready: { _ in true }, perform: { i in
            order.append(i)
            return .verified(String(i))
        }, matches: { order.contains($0) })
        XCTAssertEqual(restored?.writes, ["2", "1", "0"])
        XCTAssertEqual(restored?.changed, [])
        order.removeAll()
        let report = try await CheckedEdits.run([0, 1, 2], ready: { _ in true }, perform: { i in
            order.append(i)
            return i == 1 ? .stopped : .verified(String(i))
        }, matches: { i in
            XCTAssertEqual(order, [0], "No success check after a stopped operation")
            return i == 0
        })
        XCTAssertNil(report)
        XCTAssertEqual(order, [0, 1])
    }

    func testVoiceAndKeyboardUseTheSameUndoIntents() throws {
        for (text, expected) in [("撤销表单填写", Guide.undoFields), ("Undo these fields", .undoFields),
                                 ("撤销这次填写", .undoFill), ("Undo that fill", .undoFill), ("撤销副本", .undoCopy)] {
            let request = try Skills.resolve(text, .init(), previous: .auto)
            XCTAssertEqual(request.parsed.commands, [.guide(expected)], text)
            XCTAssertTrue(request.parsed.unresolved.isEmpty)
            XCTAssertEqual(request.scope, .auto)
        }
    }
}
