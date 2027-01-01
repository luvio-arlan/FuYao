import XCTest
@testable import FuYaoKit

final class FormTransactionTests: XCTestCase {
    private let original = FormSnapshot(
        instance: "doc-a", manual: true, submitted: 0, saves: 0,
        values: ["number": "", "dept": "", "title": "A"], choices: ["dept": ["研发", "设计"]])
    private let edits = [FormChange(id: "number", from: "", to: "00042"), FormChange(id: "dept", from: "", to: "研发")]

    func testNothingStartsWithAnUnknownOrAutomaticSubmissionMechanism() {
        XCTAssertNil(FormTransaction(before: nil, changes: edits))
        var copy = original
        copy.manual = false
        XCTAssertNil(FormTransaction(before: copy, changes: edits))
        copy = original
        copy.submitted = -1
        XCTAssertNil(FormTransaction(before: copy, changes: edits))
        copy = original
        copy.saves = Int.max
        XCTAssertNil(FormTransaction(before: copy, changes: edits))
        copy = original
        copy.saves = 1
        XCTAssertNil(FormTransaction(before: copy, changes: edits))
    }

    func testDuplicateHiddenStaleOrUnavailableChoicesRejectTheWholeGroup() {
        for bad in [FormChange(id: "secret", from: "", to: "hidden"),
                    FormChange(id: "dept", from: "", to: "销售"),
                    FormChange(id: "dept", from: "other", to: "设计"),
                    FormChange(id: "number", from: "", to: "00042")] {
            XCTAssertNil(FormTransaction(before: original, changes: [edits[0], bad]))
        }
        var duplicate = original
        duplicate.choices["dept"] = ["研发", "研发"]
        XCTAssertNil(FormTransaction(before: duplicate, changes: edits))
    }

    func testEveryStepChecksAllValuesDocumentAndCounters() throws {
        let t = try XCTUnwrap(FormTransaction(before: original, changes: edits))
        var actual = original
        XCTAssertFalse(t.ready(nil, completed: 0))
        XCTAssertTrue(t.ready(actual, completed: 0))
        XCTAssertFalse(t.ready(actual, completed: 1))
        XCTAssertFalse(t.ready(actual, completed: -1))
        XCTAssertFalse(t.ready(actual, completed: 3))
        actual.values["number"] = "00042"
        XCTAssertTrue(t.ready(actual, completed: 1))
        for mutate: (inout FormSnapshot) -> Void in [
            { $0.instance = "doc-b" }, { $0.manual = false }, { $0.submitted += 1 },
            { $0.values["title"] = "Manual" }, { $0.values["number"] = "42" }, { $0.values["dept"] = "设计" },
            { $0.choices.removeAll() }, { $0.saves += 1 }, { $0.values.removeValue(forKey: "title") }
        ] {
            var other = actual
            mutate(&other)
            XCTAssertFalse(t.ready(other, completed: 1))
        }
    }

    func testReadbackRequiresAMatchingRecordAndIndependentFieldValues() throws {
        let t = try XCTUnwrap(FormTransaction(before:original,changes:edits))
        var state = original
        let values = ["00042","研发"]
        XCTAssertTrue(t.acceptsReadback(state,values:["",""],allowSave:false))
        state.values["number"] = "00042"
        XCTAssertTrue(t.acceptsReadback(state,values:["00042",""],allowSave:false))
        XCTAssertFalse(t.acceptsReadback(state,values:values,allowSave:false))
        state.values["dept"] = "研发"
        XCTAssertTrue(t.acceptsReadback(state,values:values,allowSave:false))
        for invalid: [String?] in [["42","研发"],["00042","研发 "],["00042"],["00042","研发","A"]] {
            XCTAssertFalse(t.acceptsReadback(state,values:invalid,allowSave:false))
        }
        for mutate: (inout FormSnapshot) -> Void in [
            { $0.instance = "new" }, { $0.manual = false }, { $0.submitted += 1 },
            { $0.values["title"] = "Manual" }, { $0.values["number"] = "42" },
            { $0.values["dept"] = "设计" }, { $0.saves = 1; $0.saved = $0.values },
            { $0.choices.removeAll() }, { $0.values.removeValue(forKey:"title") }
        ] {
            var other = state
            mutate(&other)
            XCTAssertFalse(t.acceptsReadback(other,values:values,allowSave:false))
        }
        state.saves = 1
        state.saved = state.values
        XCTAssertTrue(t.acceptsReadback(state,values:values,allowSave:true))
        state.saves = 2
        XCTAssertFalse(t.acceptsReadback(state,values:values,allowSave:true))
        XCTAssertFalse(t.acceptsReadback(nil,values:values,allowSave:true))
    }

    func testReadbackCannotAcceptOutOfOrderChangesOrUnicodeNormalization() throws {
        let t = try XCTUnwrap(FormTransaction(before:original,changes:edits))
        var wrong = original
        wrong.values["dept"] = "研发"
        XCTAssertFalse(t.acceptsReadback(wrong,values:["","研发"],allowSave:false))
        let u = try XCTUnwrap(FormTransaction(before:original,changes:[.init(id:"title",from:"A",to:"é")]))
        wrong = original
        wrong.values["title"] = "é"
        XCTAssertFalse(u.acceptsReadback(wrong,values:["e\u{301}"],allowSave:false))
        XCTAssertTrue(u.acceptsReadback(wrong,values:["é"],allowSave:false))
    }

    func testExactlyOneFreshReceiptAndZeroSubmissionsProveSavingTheRequestedRecord() throws {
        let t = try XCTUnwrap(FormTransaction(before: original, changes: edits))
        var state = original
        state.values["number"] = "00042"
        state.values["dept"] = "研发"
        XCTAssertTrue(t.ready(state, completed: 2))
        XCTAssertFalse(t.saved(state))
        state.saves += 1
        XCTAssertFalse(t.saved(state))
        state.saved = state.values
        XCTAssertTrue(t.saved(state))
        XCTAssertFalse(t.ready(state, completed: 2))
        for mutate: (inout FormSnapshot) -> Void in [
            { $0.instance = "doc-b" }, { $0.submitted += 1 }, { $0.manual = false },
            { $0.saves = 0 }, { $0.saves += 1 }, { $0.values["title"] = "" },
            { $0.saved?["number"] = "42" }, { $0.saved?.removeValue(forKey: "title") }
        ] {
            var other = state
            mutate(&other)
            XCTAssertFalse(t.saved(other))
        }
        let same = try XCTUnwrap(FormTransaction(before: state, changes: []))
        XCTAssertTrue(same.saved(state), "a repeated request needs no additional save")
        state.saves += 1
        XCTAssertFalse(same.saved(state), "duplicating an already-proved save is forbidden")
    }

    func testRestoreAllowsOnlyTheActualOldValueEvenIfItIsNotAMenuChoice() throws {
        let t = try XCTUnwrap(FormTransaction(before: original, changes: edits))
        var applied = original
        applied.values = t.expected
        applied.saves = 1
        applied.saved = applied.values
        XCTAssertNil(FormTransaction(before: applied, changes: [.init(id: "dept", from: "研发", to: "")]))
        let restore = try XCTUnwrap(t.reversing(after: applied))
        XCTAssertEqual(restore.changes.map(\.id), ["dept", "number"])
        XCTAssertTrue(restore.ready(applied, completed: 0))
        var manual = applied
        manual.values["number"] = "Manual"
        XCTAssertNil(t.reversing(after: manual))
        applied.values["dept"] = ""
        XCTAssertTrue(restore.ready(applied, completed: 1))
        applied.values["number"] = ""
        XCTAssertTrue(restore.ready(applied, completed: 2))
        applied.saved = applied.values
        XCTAssertFalse(restore.ready(applied, completed: 2))
    }

    func testAChangedChoiceListInvalidatesTheOriginalBindingEvenForEquivalentUnicode() throws {
        var state = original
        state.choices["dept"] = ["Mária", "研发"]
        let t = try XCTUnwrap(FormTransaction(before: state, changes: edits))
        state.choices["dept"] = ["Ma\u{301}ria", "研发"]
        XCTAssertFalse(t.ready(state, completed: 0))
    }

    func testOldReceiptMustMatchEveryUTF8ByteIncludingUneditedValues() throws {
        var state = original
        state.values["title"] = "Ma\u{301}ria"
        state.saves = 1
        state.saved = state.values
        state.saved?["title"] = "Mária"
        let t = try XCTUnwrap(FormTransaction(before: state, changes: []))
        XCTAssertFalse(t.saved(state))
        state.saved = state.values
        XCTAssertFalse(t.saved(state), "neither a stale counter nor canonical equivalence is evidence")
        state.saves += 1
        XCTAssertTrue(t.saved(state))
    }
}
