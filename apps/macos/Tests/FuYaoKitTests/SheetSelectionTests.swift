import XCTest
@testable import FuYaoKit

@MainActor
final class SheetSelectionTests: XCTestCase {
    private var folder: URL!
    private var form: URL { folder.appending(path: "MultiForm.xlsx") }
    private var list: URL { folder.appending(path: "MultiList.xlsx") }
    private let fm = FileManager.default
    private let join = "Fill MultiForm.xlsx from MultiList.xlsx by ID"

    override func setUp() async throws {
        folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = URL(filePath: #filePath).appending(path: "../../../../../fixtures/spreadsheets").standardized
        for name in ["MultiForm.xlsx", "MultiList.xlsx", "Template.xlsx"] {
            try fm.copyItem(at: original.appending(path: name), to: folder.appending(path: name))
        }
    }

    override func tearDown() async throws { try? fm.removeItem(at: folder) }

    private func settle(_ e: TaskEngine) async throws {
        for _ in 0..<200 {
            if !e.busy || e.confirmation != nil || e.question != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out in \(e.phase)")
    }

    private func namedTables() throws -> (URL, URL) {
        let source = folder.appending(path: "新生名单.xlsx")
        let book = folder.appending(path: "春季名册.xlsx")
        let original = URL(filePath: #filePath).appending(path: "../../../../../fixtures/spreadsheets").standardized
        try fm.copyItem(at: original.appending(path: "Source.xlsx"), to: source)
        try fm.copyItem(at: folder.appending(path:"Template.xlsx"), to: book)
        return (source,book)
    }

    func testSpokenJoinWaitsForExplicitSelectionOfInexactRequestedWorkbook() async throws {
        let (source, book) = try namedTables()
        let before = try Data(contentsOf: book)
        let e = TaskEngine(support: nil)
        e.add([source,book])
        e.submit("按「编号」把新生名单里的信息补齐到本学期的名册，已有的姓名请保留。",source:"voice")
        try await settle(e)
        let q = try XCTUnwrap(e.question, "\(e.notice?.text ?? "")")
        XCTAssertEqual(q.options, ["春季名册.xlsx"])
        XCTAssertTrue(q.text.contains("新生名单.xlsx"))
        XCTAssertTrue(q.text.contains("春季名册.xlsx"))
        XCTAssertTrue(q.localCheck)
        XCTAssertNil(e.confirmation)
        XCTAssertNil(e.output)
        e.submit("不是那份", source: "voice")
        XCTAssertEqual(e.question,q)
        e.submit("确认。", source: "voice")
        try await settle(e)
        XCTAssertEqual(e.sheetReceipt?.report.changes.count,13)
        XCTAssertEqual(e.sheetReceipt?.key, "编号")
        XCTAssertEqual(e.current.map(\.status), [.verified])
        XCTAssertNotEqual(e.output,book)
        XCTAssertEqual(try Data(contentsOf:book),before)
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertFalse(e.ledger.events.contains { ["screen_read","control_snapshot","model_request"].contains($0.name) })
    }

    func testMissingKeyAlwaysAsksEvenWithOneCandidateAndCannotMutateInPlace() async throws {
        let (source, book) = try namedTables()
        let before = try Data(contentsOf: book)
        for reply in ["编号","第一个", "yes"] {
            let e = TaskEngine(support: nil)
            e.add([book,source])
            e.submit("请根据新生名单把春季名册补全。",source:"voice")
            try await settle(e)
            let q = try XCTUnwrap(e.question, "\(e.notice?.text ?? "")")
            XCTAssertEqual(q.options, ["编号"])
            XCTAssertNil(e.confirmation)
            XCTAssertNil(e.output)
            XCTAssertTrue(q.localCheck)
            XCTAssertTrue(q.text.contains("编号"))
            for wrong in ["姓名","发送邮件","下一页", "好", "不确定", "发送", "允许执行"] {
                e.submit(wrong,source:"voice")
                XCTAssertEqual(e.question,q, wrong)
                XCTAssertNil(e.output)
            }
            e.submit(reply, source: "voice")
            try await settle(e)
            XCTAssertEqual(e.sheetReceipt?.report.changes.count,13, "\(reply) \(e.notice?.text ?? "")")
            XCTAssertEqual(e.sheetReceipt?.key, "编号")
            XCTAssertEqual(e.turn,1)
            XCTAssertEqual(e.current.map(\.status), [.verified])
            XCTAssertNotEqual(e.output,book)
            XCTAssertEqual(try Data(contentsOf:book),before)
            XCTAssertEqual(e.egressBytes,0)
        }
    }

    func testKeyQuestionsCannotAuthorizeChangedFilesOrSurviveCancellation() async throws {
        let (source, book) = try namedTables()
        let e = TaskEngine(support: nil)
        e.add([book,source])
        let phrase = "Fill 春季名册 from 新生名单."
        e.submit(phrase)
        try await settle(e)
        let first = try XCTUnwrap(e.question)
        e.stop()
        e.submit(phrase)
        try await settle(e)
        let q = try XCTUnwrap(e.question)
        XCTAssertNotEqual(first.id,q.id)
        e.answerOption(1,questionID:first.id)
        XCTAssertEqual(q,e.question)
        try Data("changed".utf8).write(to:source)
        e.answerOption(1,questionID:q.id)
        try await settle(e)
        XCTAssertNil(e.output)
        XCTAssertNil(e.sheetReceipt)
        XCTAssertNil(e.consent)
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:folder.path).count,5)
    }

    func testReadOnlyCheckSendsNoNamesOrContentsAndLeavesEveryFileUntouched() async throws {
        let template = folder.appending(path: "Template.xlsx")
        let before = try Data(contentsOf: template)
        let e = TaskEngine(support: nil)
        e.add([template])
        for text in ["先看看模板里哪些是空白，别动手。", "Please inspect only the blank fields in the template first. Wait for me before making changes."] {
            e.submit(text, source: "voice")
            try await settle(e)
            let answer = try XCTUnwrap(e.answer?.text, "\(e.notice?.text ?? "")")
            XCTAssertEqual(e.route, .local)
            XCTAssertEqual(e.interaction, .ask)
            XCTAssertTrue(answer.contains("16"), answer)
            XCTAssertTrue(answer.contains("B2"), answer)
            XCTAssertTrue(answer.contains("D7"), answer)
            XCTAssertEqual(e.answer?.blankCheck?.ranges, "B2:D2   B3   D3   B4:D4   C5:D5   B6:D6   B7:D7")
            for token in ["已有姓名","已分组","0001","0088","林青","E2","A10"] { XCTAssertFalse(answer.contains(token)) }
            XCTAssertNil(e.output)
            XCTAssertNil(e.confirmation)
            XCTAssertNil(e.consent)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertEqual(e.egressBytes,0)
            XCTAssertFalse(e.ledger.events.contains { ["screen_read","control_snapshot","model_request"].contains($0.name) })
        }
        XCTAssertEqual(try Data(contentsOf:template), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).count, 3)
    }

    func testBlankAddressGroupsNeverBridgeGapsOrRows() {
        let result = SheetReport.Blanks(header: 1, rows: 3, columns: 30, count: 6,
                                        sample: ["X2","Y2","Z2","AA2","AC2","A3"])
        let view = BlankCheck(sheet:"Office",result:result)
        XCTAssertEqual(view.ranges, "X2:AA2   AC2   A3")
        XCTAssertTrue(view.description.contains("Y2"))
    }

    func testOnlyReadTheWorkbookAndTabSelectedByTheUser() async throws {
        let e = TaskEngine(support: nil)
        e.add([form, list])
        e.submit("Check the workbook for blank cells")
        try await settle(e)
        XCTAssertEqual(e.question?.options, ["MultiForm.xlsx","MultiList.xlsx"])
        e.answerOption(1)
        try await settle(e)
        XCTAssertEqual(e.question?.options.first, "春季")
        e.heard("第二个")
        try await settle(e)
        XCTAssertTrue(e.answer?.text.contains("秋季") == true)
        XCTAssertFalse(e.answer?.text.contains("春季") == true)
        XCTAssertNil(e.output)
        XCTAssertTrue(e.steps.isEmpty)
    }

    func testReplacedWorkbookCannotBeCheckedAsIfItWereTheOriginal() async throws {
        let e=TaskEngine(support:nil)
        let template = folder.appending(path:"Template.xlsx")
        e.add([template])
        try Data("changed".utf8).write(to:template)
        e.submit("检查空白单元格")
        try await settle(e)
        XCTAssertNil(e.answer)
        XCTAssertEqual(e.notice?.text, WorkbookError(code:"changed").localizedDescription)
    }

    func testDirectNamedJoinNeverGuessesAnAttachmentOrWorksheet() async throws {
        let e = TaskEngine(support: nil)
        e.add([form, list])
        let original = try Data(contentsOf: form)
        e.submit("按ID把MultiList.xlsx的「Group B」填入MultiForm.xlsx的「Winter Term」")
        try await settle(e)
        let review = try XCTUnwrap(e.sheetReceipt, "\(e.notice?.text ?? "")")
        XCTAssertEqual(review.report.sheet, "Winter Term")
        XCTAssertEqual(review.report.changes.map(\.value), ["Avery", "林青", "Group B"])
        XCTAssertNil(e.question)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertEqual(try Data(contentsOf: form), original)
        for name in ["内部", "冬", "Missing"] {
            e.submit("Fill MultiForm.xlsx[\(name)] from MultiList.xlsx[Group B] by ID")
            try await settle(e)
            XCTAssertTrue(e.current.isEmpty)
            XCTAssertNil(e.question)
            XCTAssertEqual(e.notice?.text, WorkbookError(code: "sheet").localizedDescription)
        }
    }

    func testLocalQuestionsPaginateAcceptNumbersAndNeverTreatNamesAsCommands() async throws {
        let e = TaskEngine(support: nil)
        e.add([form, list])
        e.submit(join)
        try await settle(e)
        let turn = e.turn
        let first = try XCTUnwrap(e.question)
        XCTAssertEqual(first.options, ["春季", "秋季", "短期", "冬季"])
        XCTAssertTrue(first.text.contains("MultiForm.xlsx"))
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertNil(e.output)
        for line in ["内部", "No such sheet", "send an email", "Open Notes", "number 9"] {
            e.submit(line, source: "voice")
            XCTAssertEqual(first, e.question)
            XCTAssertEqual(e.turn, turn)
            XCTAssertEqual(e.egressBytes, 0)
        }
        e.submit("下一页", source: "voice")
        XCTAssertEqual(e.question?.options, ["Winter Term", "夏季"])
        e.answerOption(1, questionID: first.id)
        XCTAssertEqual(e.question?.options, ["Winter Term", "夏季"])
        e.submit("Previous page")
        XCTAssertEqual(e.question?.options, first.options)
        e.submit("winter term", source: "voice")
        try await settle(e)
        XCTAssertEqual(e.question?.options, ["Group A", "Group B"])
        XCTAssertNil(e.output)
        e.submit("第二个", source: "voice")
        try await settle(e)
        let report = try XCTUnwrap(e.sheetReceipt?.report)
        XCTAssertEqual(report.sheet, "Winter Term")
        XCTAssertEqual(report.sourceSheet, "Group B")
        XCTAssertEqual(report.changes.map(\.value), ["Avery", "林青", "Group B"])
        XCTAssertEqual(e.turn, turn)
        XCTAssertEqual(e.current.map(\.status), [.verified])
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testWorkbookAndSourceCanBeSelectedWithoutPronouncingFilenames() async throws {
        let e = TaskEngine(support: nil)
        e.add([form, list])
        e.submit("按 ID 填表", source: "voice")
        try await settle(e)
        let books = try XCTUnwrap(e.question)
        XCTAssertEqual(books.options, ["MultiForm.xlsx", "MultiList.xlsx"])
        e.submit("第一个", source: "voice")
        try await settle(e)
        XCTAssertEqual(e.question?.options, ["春季", "秋季", "短期", "冬季"])
        e.submit("冬季", source: "voice")
        try await settle(e)
        e.submit("Group B", source: "voice")
        try await settle(e)
        let review = try XCTUnwrap(e.sheetReceipt)
        XCTAssertEqual(review.report.sheet, "冬季")
        XCTAssertEqual(review.report.sourceSheet, "Group B")
        XCTAssertEqual(review.report.changes.map(\.value), ["Avery", "林青", "Group B"])
        XCTAssertNil(e.question)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertEqual(e.turn, 1)
    }

    func testExplicitWorksheetForOneOrMoreCellsNeverBecomesADesktopFill() async throws {
        let e = TaskEngine(support: nil)
        e.add([form])
        for request in [
            "在工作表「秋季」中，B2填入林青，B3填入「00015」",
            "On sheet “秋季”, fill cell B2 with 林青, B3 with “00015”"
        ] {
            e.submit(request)
            try await settle(e)
            let review = try XCTUnwrap(e.sheetReceipt, "\(e.notice?.text ?? "")")
            XCTAssertEqual(review.report.sheet, "秋季")
            XCTAssertEqual(review.report.changes.map(\.value), ["林青", "00015"])
            XCTAssertNil(e.question)
            XCTAssertEqual(e.egressBytes, 0)
        }
    }

    func testDirectCellAlwaysWaitsForChoiceAndRechecksOriginal() async throws {
        let e = TaskEngine(support: nil)
        e.add([form])
        e.submit("Fill cell B2 with Lin")
        try await settle(e)
        XCTAssertEqual(e.question?.options.count, 4)
        XCTAssertNil(e.output)
        try Data("externally edited".utf8).write(to: form)
        e.answerOption(2)
        try await settle(e)
        XCTAssertEqual(e.notice?.text, WorkbookError(code: "changed").localizedDescription)
        XCTAssertNil(e.output)
        XCTAssertTrue(e.current.isEmpty)
    }

    func testStopOrChangingTheAttachmentsCannotReviveAnOldChoice() async throws {
        for action in 0...3 {
            let e = TaskEngine(support: nil)
            e.add([form, list])
            e.submit(join)
            try await settle(e)
            guard e.question != nil else { return XCTFail("Never guessed the default tab") }
            switch action {
            case 0: e.stop()
            case 1: e.remove(try XCTUnwrap(e.materials.first))
            case 2: e.submit("取消", source: "voice")
            default: e.pilot?.cancel()
            }
            await e.pilot?.value
            e.answerOption(1)
            XCTAssertNil(e.question)
            XCTAssertNil(e.output)
            XCTAssertFalse(e.busy)
            XCTAssertTrue(e.current.isEmpty)
            XCTAssertEqual(e.egressBytes, 0)
        }
    }

    func testRapidStopAfterAChoiceNeverSchedulesACopyOrResumesAnOlderPicker() async throws {
        let e = TaskEngine(support: nil)
        e.add([form])
        let before = try Data(contentsOf: form)
        for i in 0..<45 {
            e.submit("Fill cell B2 with 000\(i)")
            try await settle(e)
            let prompt = try XCTUnwrap(e.question)
            let pilot = try XCTUnwrap(e.pilot)
            switch i % 3 {
            case 0:
                e.answerOption(1, questionID: prompt.id)
                e.stop()
            case 1:
                e.submit("下一页")
                e.hear("停止")
                e.answerOption(1, questionID: prompt.id)
            default:
                pilot.cancel()
                e.stop()
                e.submit("Fill cell B2 with Test")
                try await settle(e)
                let current = try XCTUnwrap(e.question)
                e.answerOption(1, questionID: prompt.id)
                XCTAssertEqual(e.question, current)
                e.submit("Cancel", source: "voice")
            }
            await pilot.value
            await e.pilot?.value
            XCTAssertNil(e.question)
            XCTAssertNil(e.localReply)
            XCTAssertFalse(e.busy)
            XCTAssertNil(e.output)
            XCTAssertTrue(e.steps.isEmpty)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).count, 3)
        XCTAssertEqual(try Data(contentsOf: form), before)
    }

    func testInvalidSheetBatchesStayLocalAndNeverTargetAWindow() async throws {
        let e = TaskEngine(support: nil)
        e.add([form])
        for text in ["在工作表「秋季」中，B2填入林青，姓名填入王禾", "On sheet People, fill the email field with Jo", "在工作表「秋季」，B2填入王燕，C0填入5"] {
            e.submit(text, source: "voice")
            try await settle(e)
            XCTAssertEqual(e.notice?.text, WorkbookError(code: "address").localizedDescription)
            XCTAssertNil(e.confirmation)
            XCTAssertNil(e.question)
            XCTAssertNil(e.output)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
        }
    }

    func testModelJoinCannotInventTabsAndNeedsApprovalAfterLocalDisambiguation() async throws {
        let e = TaskEngine(support: nil)
        e.add([form, list])
        e.begin("Merge these spreadsheets by their ID", source: "keyboard")
        let instruction = "Merge these spreadsheets by their ID"
        let names = ["name": "MultiForm.xlsx", "source": "MultiList.xlsx", "key": "ID"]
        var guess = names
        guess["sheet"] = "夏季"
        guess["sourceSheet"] = "Group A"
        let result = try await e.modelSheet(guess, operation: "fill_sheet", inspected: [], permitted: AttachmentScope(e.materials), instruction: instruction)
        XCTAssertFalse(result.ok)
        XCTAssertNil(e.confirmation)
        XCTAssertNil(e.output)
        e.phase = .working
        e.pilot = Task {
            defer { if !Task.isCancelled { e.phase = .idle } }
            _ = try? await e.modelSheet(names, operation: "fill_sheet", inspected: [], permitted: AttachmentScope(e.materials), instruction: instruction)
        }
        try await settle(e)
        e.submit("秋季")
        try await settle(e)
        e.answerOption(2)
        try await settle(e)
        let proposal = try XCTUnwrap(e.confirmation?.sheet)
        XCTAssertTrue(proposal.proposedByModel)
        XCTAssertTrue(proposal.destinationCaption.contains("秋季"))
        XCTAssertTrue(try XCTUnwrap(proposal.sourceCaption).contains("Group B"))
        XCTAssertFalse(fm.fileExists(atPath: proposal.destination.path))
        e.answer(true)
        try await settle(e)
        XCTAssertEqual(e.sheetReceipt, proposal)
        XCTAssertTrue(fm.fileExists(atPath: proposal.destination.path))
    }

    func testOnlyBOMMarkedUTF16AndValidChineseTablesAreTranscodedAfterHashCheck() async throws {
        let typed = "编号\t姓名\t说明\r\n0001\t林青\t\"一行\r\n二行\"\r\n"
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        for (encoding, prefix): (String.Encoding, [UInt8]) in [
            (.utf16LittleEndian, [255, 254]), (.utf16BigEndian, [254, 255]),
            (.init(rawValue: gb), []), (.utf8, [239, 187, 191]),
        ] {
            let file = folder.appending(path: "list.tsv")
            let data = try Data(prefix) + XCTUnwrap(typed.data(using: encoding))
            try data.write(to: file)
            let input = try MaterialFile(url: file)
            XCTAssertTrue(input.text.hasPrefix("编号\t姓名"))
            XCTAssertEqual(try input.currentBytes(), Data(typed.utf8))
            let e = TaskEngine(support: nil)
            e.add([file, folder.appending(path: "Template.xlsx")])
            e.submit("按编号填表")
            try await settle(e)
            XCTAssertEqual(e.sheetReceipt?.report.changes.first?.value, "林青")
            XCTAssertEqual(try Data(contentsOf: file), data)
            try Data("changed".utf8).write(to: file)
            XCTAssertThrowsError(try input.currentBytes())
        }
    }

    func testBinaryOrTruncatedTablesAreNeverUsedAsText() throws {
        let file = folder.appending(path: "list.csv")
        for bytes: [UInt8] in [[0, 65, 0, 66], [255, 254, 65, 0, 53], [239, 187, 191, 0xff], [255, 254, 0, 0, 65, 0, 0, 0]] {
            try Data(bytes).write(to: file)
            XCTAssertThrowsError(try MaterialFile(url: file))
        }
    }
}
