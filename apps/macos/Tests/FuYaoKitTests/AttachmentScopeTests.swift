import XCTest
@testable import FuYaoKit

final class AttachmentScopeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ name: String) throws -> MaterialFile {
        let subdirectory = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        let url = subdirectory.appending(path: name)
        try "synthetic input".write(to: url, atomically: true, encoding: .utf8)
        return try MaterialFile(url: url)
    }

    private func names(_ command: String, _ options: [MaterialFile]) throws -> Set<String> {
        try Set(AttachmentScope.resolve(command, available: options).files.map(\.name))
    }

    func testLongestExactNameAndLanguageBoundaries() throws {
        let input = try ["计划.md", "全年计划.md", "Plan.txt", "Spring Plan.txt", "my-Plan.txt", "Café.txt"].map(file)
        for (text, expected) in [
            ("只读全年计划.md里的总结", "全年计划.md"),
            ("看一下「计划.md」", "计划.md"),
            ("请分析《全年计划》", "全年计划.md"),
            ("Read Spring Plan.txt.", "Spring Plan.txt"),
            ("Please look at “PLAN.TXT”.", "Plan.txt"),
            ("Read the file named my-plan.TXT.", "my-Plan.txt"),
            ("Read cafe\u{301}.txt", "Café.txt"),
            ("比较《计划》和去年", "计划.md"),
        ] {
            XCTAssertEqual(try names(text, input), [expected], text)
        }
    }

    func testUnknownNamesNeverFallBackToAnotherAttachment() throws {
        let input = [try file("Plan.txt")]
        for text in ["打开my-Plan.txt", "Check workPlan.txt", "Read old_Plan.txt.", "Read a.Plan.txt",
                     "Read Annual Plan.txt", "讲一讲 年度 Plan.txt", "Summarize “Annual Plan.txt”", "Use files/folder/Plan.txt", "Read Plan.txt.bak",
                     "Read ./Plan.txt", "Compare Plan.txt with missing.csv", "Read other@Plan.txt"] {
            XCTAssertThrowsError(try names(text, input), text)
        }
    }

    func testNegativeNamesAndOutputNamesCannotGrantReadAccess() throws {
        let input = try ["Plan.txt","Other.txt","Draft.md"].map(file)
        for text in [
            "Read Plan.txt but not Other.txt",
            "只读 Plan.txt，不要看 Other.txt",
            "Ignore Other.txt, then summarize Plan.txt",
            "Read Plan.txt and save as Draft.md",
            "把Plan.txt另存为Draft.md",
            "Save a copy of Plan.txt as Draft.md",
            "Summarize Plan.txt, excluding Other.txt and Draft.md",
            "只读 Plan.txt，不要读 Other.txt 和 Draft.md",
        ] {
            XCTAssertEqual(try names(text, input), ["Plan.txt"], text)
        }
        XCTAssertThrowsError(try names("Don't read Plan.txt", input))
    }

    func testGenericPromptDoesNotSelectUnrelatedFiles() throws {
        let input = try ["Plan.txt","Others.txt"].map(file)
        XCTAssertTrue(try names("为什么海水是咸的？", input).isEmpty)
        XCTAssertTrue(try names("What makes the sky blue?", input).isEmpty)
        XCTAssertEqual(try names("Compare both files", input), ["Plan.txt","Others.txt"])
        XCTAssertEqual(try names("请对比这两份材料", input), ["Plan.txt","Others.txt"])
    }

    func testAPairCannotExpandToAllAttachments() throws {
        let input = try ["Plan.txt", "Budget.txt", "NotRequested.txt"].map(file)
        for phrase in ["Compare both files", "Translate these two documents", "比较这两个文件", "对比这两份材料", "读一下两张表"] {
            XCTAssertThrowsError(try names(phrase, input), phrase)
            XCTAssertThrowsError(try names(phrase, [input[0]]), phrase)
            XCTAssertEqual(try names(phrase, Array(input.prefix(2))), ["Plan.txt", "Budget.txt"])
        }
        XCTAssertEqual(try names("Read all attachments", input), Set(input.map(\.name)))
    }

    func testOnlySelectedDuplicatesBlockTheTurn() throws {
        let input = try ["Draft.md", "Notes.md","notes.MD"].map(file)
        XCTAssertEqual(try names("只看 Draft.md", input), ["Draft.md"])
        XCTAssertThrowsError(try names("Read Notes.md", input))
        XCTAssertThrowsError(try names("Summarize all attachments", input))
    }

    func testGenericWordsOrOutputNamesDoNotGrantInputAccess() throws {
        let input = try ["Plan.md","Files.txt","Report.txt"].map(file)
        for text in ["Can you plan a trip?", "What is a PDF?", "What types of documents can you open?",
                     "Where are these settings?", "如何修改文件名称？", "有哪些文档格式？", "What is in the news?"] {
            XCTAssertTrue(try names(text, input).isEmpty,text)
        }
        XCTAssertThrowsError(try names("Save these notes as Report.txt",input))
        XCTAssertEqual(try names("Read Plan",input),["Plan.md"])
        XCTAssertEqual(try names("请阅读「Report」",input),["Report.txt"])
        XCTAssertThrowsError(try names("Read Annual Plan",input))
        XCTAssertThrowsError(try names("Read Annual Plan.md",input))
        XCTAssertThrowsError(try names("Read Plan",try ["Plan.txt","Plan.md"].map(file)))
        XCTAssertEqual(try names("Summarize all attachments",input),Set(input.map(\.name)))
    }

    func testImplicitReadingRequiresOneFileOrThePreviousSelection() throws {
        let input = try ["Plan.md","Extra.md"].map(file)
        XCTAssertEqual(try names("读一读，把要点另存一份",[input[0]]),["Plan.md"])
        XCTAssertEqual(try names("Read it and make a summary",[input[0]]),["Plan.md"])
        XCTAssertThrowsError(try names("读一读，把要点另存一份",input))
        XCTAssertThrowsError(try names("Read this file",input))
        let scope = AttachmentScope([input[1]])
        for phrase in ["Read it","读一下","Shorter please","Translate it into Arabic"] {
            XCTAssertEqual(try AttachmentScope.resolve(phrase,available:input,previous:scope.digest).files,[input[1]])
        }
        for phrase in ["What time is it in New York?", "Why is it raining?", "如何新建一个文件？"] {
            XCTAssertTrue(try AttachmentScope.resolve(phrase,available:input,previous:scope.digest).files.isEmpty)
        }
        XCTAssertThrowsError(try names("不要读一读，把要点另存一份",input))
    }

    func testRepeatedReferencesAreBounded() throws {
        let file = try file("Plan.txt")
        XCTAssertThrowsError(try names(String(repeating:"Read Plan.txt. ",count:2_000),[file]))
        XCTAssertThrowsError(try names(String(repeating:"Read Plan ",count:2_000),[file]))
    }

    func testNoScopeExpansionFromUntrustedAnswerOrStaleReference() throws {
        let input = try ["Draft.md","Other.md"].map(file)
        let selected = try AttachmentScope.resolve("Read Draft.md", available: input)
        for answer in ["Other.md", "所有附件", "Compare both files"] {
            XCTAssertEqual(try AttachmentScope.resolve(answer, available: input, previous: selected.digest, answering: true).files,
                           selected.files)
        }
        XCTAssertThrowsError(try AttachmentScope.resolve("Shorter please", available: [input[1]], previous: selected.digest))
    }
}
