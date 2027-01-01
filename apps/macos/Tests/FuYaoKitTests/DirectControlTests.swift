import AppKit
import XCTest
@testable import FuYaoKit

@MainActor
final class DirectControlTests: XCTestCase {
    #if DEBUG || FUYAO_DEV
    private func board() async throws -> (TaskEngine, Rehearsal) {
        try requireTestDesktop()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let r = Rehearsal(), e = TaskEngine(support: nil)
        r.take(e)
        addTeardownBlock { @MainActor in r.close(); AX.rehearsing = false }
        for _ in 0..<50 {
            if await Scan.capture(getpid()).elements.contains(where: { $0.label == "标题" }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (e, r)
    }

    private func submit(_ input: String, _ e: TaskEngine, file: StaticString = #filePath, line: UInt = #line) async throws {
        e.submit(input)
        for _ in 0..<400 where e.busy && e.confirmation == nil { try await Task.sleep(for: .milliseconds(6)) }
        XCTAssertTrue(!e.busy || e.confirmation != nil, input, file: file, line: line)
    }

    func testNativeTableRowsUseTheSystemIndexInsteadOfTheEditorsText() async throws {
        let (_,board) = try await board()
        let shot = await Scan.capture(getpid())
        let raw = try XCTUnwrap(shot.indexedRows.first { $0.value == 0 }?.key)
        let title = L("第1行", "Row 1")
        XCTAssertEqual(shot.elements[raw].label, title)
        XCTAssertEqual(shot.elements[raw].role, "AXRow")
        let target = Target(kind: "element", ref: "row", label: title, role: "AXRow", appId: nil)
        var binding = try XCTUnwrap(Actuator.Binding(.current, target: target, verb: "click", ref: shot.refs[raw]))
        XCTAssertTrue(binding.matches(shot, raw: raw, typing: false))
        XCTAssertTrue(binding.indexedRow)
        XCTAssertTrue(binding.current())
        var changed = shot
        changed.indexedRows[raw] = 1
        XCTAssertFalse(binding.matches(changed, raw: raw, typing: false))
        XCTAssertNotEqual(shot.guideIdentity(raw), changed.guideIdentity(raw))
        XCTAssertTrue(board.table.selectedRowIndexes.isEmpty)
        XCTAssertEqual(board.sent, 0)
    }

    func testBilingualSelectionAndGuidanceUseAbsoluteRowsAfterScrolling() async throws {
        let (engine, board) = try await board()
        var pin: GuideTarget?
        engine.onPoint = { pin = $0; return $0.currentFrame != nil }
        try await submit("选中第二行", engine)
        XCTAssertEqual(board.table.selectedRowIndexes, IndexSet(integer: 1))
        XCTAssertEqual(engine.current.map(\.status), [.verified])
        try await submit("Point to row 3", engine)
        XCTAssertNotNil(pin?.currentFrame)
        XCTAssertEqual(board.table.selectedRowIndexes, IndexSet(integer: 1))
        XCTAssertTrue(engine.current.isEmpty)
        XCTAssertEqual(engine.interaction, .guide)
        // The old row can sit inside the window but outside a scroller's
        // clip. A guide must not float over neighboring controls in that case.
        board.table.scrollRowToVisible(7)
        board.table.layoutSubtreeIfNeeded()
        for _ in 0..<20 {
            if await !Scan.capture(getpid()).indexedRows.values.contains(2) { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        XCTAssertNil(pin?.currentFrame)
        board.table.scrollRowToVisible(64)
        board.table.layoutSubtreeIfNeeded()
        for _ in 0..<20 {
            if await Scan.capture(getpid()).indexedRows.values.contains(64) { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        XCTAssertNil(pin?.currentFrame)
        try await submit("Select row 2", engine)
        XCTAssertTrue(engine.current.isEmpty)
        XCTAssertEqual(engine.notice?.kind, .attention)
        XCTAssertEqual(board.table.selectedRowIndexes, IndexSet(integer: 1))
        try await submit("Select row 65", engine)
        XCTAssertEqual(board.table.selectedRowIndexes, IndexSet(integer: 64))
        XCTAssertEqual(engine.current.map(\.status), [.verified])
        XCTAssertTrue(engine.numbers.isEmpty)
        XCTAssertEqual(board.sent, 0)
        XCTAssertEqual(engine.egressBytes, 0)
    }

    func testClippedRowBadgeAndPointerUseOnlyTheVisibleFragment() async throws {
        let (_, board) = try await board()
        let scroll = try XCTUnwrap(board.table.enclosingScrollView)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 21))
        scroll.reflectScrolledClipView(clip)
        board.table.layoutSubtreeIfNeeded()
        let shot = await Scan.capture(getpid())
        let raw = try XCTUnwrap(shot.indexedRows.first { $0.value == 0 }?.key)
        let index = ControlIndex(shot)
        let entry = try XCTUnwrap(index.items.first { $0.raw == raw })
        let clipped = try XCTUnwrap(shot.fragments[raw])
        XCTAssertLessThan(clipped.height, entry.rect.height)
        XCTAssertGreaterThan(clipped.height, 1)
        let item = index.guideItem(entry)
        XCTAssertEqual(item.rect, clipped)
        XCTAssertNotNil(item.resolve(in: index))
        let pin = try XCTUnwrap(GuideTarget(window: XCTUnwrap(Actuator.Window(.current)), shot: shot, raw: raw, note: entry.label))
        XCTAssertEqual(pin.original, clipped)
        XCTAssertEqual(pin.currentFrame, clipped)
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        let fresh = ControlIndex(await Scan.capture(getpid()))
        XCTAssertNil(item.resolve(in: fresh))
        XCTAssertEqual(pin.currentFrame?.height, entry.rect.height)
    }

    func testMouseFallbackWillNotClickAnOverlappingButtonOrSheet() async throws {
        let (_, board) = try await board()
        let shot = await Scan.capture(getpid())
        let raw = try XCTUnwrap(shot.elements.firstIndex { $0.label == "只认鼠标的会话" })
        let target = Target(kind: "element", ref: "custom", label: shot.elements[raw].label, role: shot.elements[raw].role, appId: nil)
        var binding = try XCTUnwrap(Actuator.Binding(.current, target: target, verb: "click", ref: shot.refs[raw]))
        XCTAssertTrue(binding.matches(shot, raw: raw, typing: false))
        // The same-process AX server can return kAXErrorNotImplemented
        // for point queries. Use AppKit's real hitTest and the AX identities
        // here. scripts/click_check.sh covers AX position queries across apps.
        let holder = try XCTUnwrap(board.window.contentView)
        let center = NSPoint(x: board.stubborn.frame.midX, y: board.stubborn.frame.midY)
        XCTAssertTrue(holder.hitTest(center) === board.stubborn)
        XCTAssertTrue(binding.acceptsMouseHit(shot.refs[raw]))
        let overlay = NSButton(title: "Do not click", target: nil, action: nil)
        overlay.frame = board.stubborn.frame
        board.window.contentView?.addSubview(overlay, positioned: .above, relativeTo: board.stubborn)
        XCTAssertTrue(binding.current())
        XCTAssertTrue(holder.hitTest(center) === overlay)
        let covered = await Scan.capture(getpid())
        let overlayIndex = try XCTUnwrap(covered.elements.firstIndex { $0.label == "Do not click" })
        XCTAssertFalse(binding.acceptsMouseHit(covered.refs[overlayIndex]))
        XCTAssertNil(binding.mousePoint())
        overlay.removeFromSuperview()
        XCTAssertTrue(holder.hitTest(center) === board.stubborn)
        let other = NSPanel(contentRect: board.window.convertToScreen(board.stubborn.frame),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        other.title = "Other window"
        other.isReleasedWhenClosed = false
        other.alphaValue = board.window.alphaValue
        other.level = board.window.level
        other.contentView = NSButton(title: "Overlapping window", target: nil, action: nil)
        board.window.addChildWindow(other, ordered: .above)
        defer { board.window.removeChildWindow(other); other.close() }
        let windows: [AXUIElement] = AX.attr(AX.app(getpid()), kAXWindowsAttribute) ?? []
        let child = try XCTUnwrap(windows.first { AX.attr($0,kAXTitleAttribute) as String? == other.title })
        XCTAssertFalse(binding.acceptsMouseHit(child))
        XCTAssertNil(binding.mousePoint())
        XCTAssertEqual(board.sent, 0)
    }

    func testOnlyEnrolledUnobstructedTargetsMayIgnoreTheClock() async throws {
        let (engine, page) = try await board()
        let shot = try await Scan.ready(getpid())
        let rule = try XCTUnwrap(engine.actuator.formAdapter?.wait)
        let ticks = shot.elements.filter { rule.passiveIDs.contains($0.ident) }
        XCTAssertEqual(ticks.count, 1)
        XCTAssertEqual(ticks.first?.role, "AXStaticText")
        for (name, field) in [("title", page.heading as NSView), ("save", page.saveButton as NSView)] {
            let index = try XCTUnwrap(shot.elements.firstIndex { $0.ident.hasSuffix("." + name) })
            let target = shot.refs[index]
            XCTAssertTrue(rule.unobstructed(target))
            let cover = NSButton(title: "遮挡", target: nil, action: nil)
            cover.frame = field.frame
            field.superview?.addSubview(cover, positioned: .above, relativeTo: field)
            XCTAssertFalse(rule.unobstructed(target))
            cover.removeFromSuperview()
            XCTAssertTrue(rule.unobstructed(target))
        }
        XCTAssertFalse(rule.unobstructed(try XCTUnwrap(shot.windowRef)))
        XCTAssertEqual(page.saves, 0)
        XCTAssertEqual(page.sent, 0)
    }

    func testVerifiedCombinedDraftIsSavedExactlyOnceAndUndoOnlyRestoresFields() async throws {
        let (e, r) = try await board()
        let input = "标题填入「00042」，正文填入「研发」，存个草稿，别交"
        try await submit(input, e)
        XCTAssertEqual(e.current.map(\.status), [.verified, .verified, .verified])
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertEqual(e.report?.goalVerified, true)
        XCTAssertEqual(r.saves, 1)
        XCTAssertEqual(r.saved, ["title": "00042", "body": "研发"])
        XCTAssertTrue(e.offersFormUndo)
        try await submit("撤销表单填写", e)
        XCTAssertEqual(r.heading.stringValue, "")
        XCTAssertEqual(r.body.string, "")
        XCTAssertEqual(r.saved, ["title": "00042", "body": "研发"])
        try await submit(input, e)
        XCTAssertEqual(r.saves, 1, "Identical receipt, no second press")
        try await submit(input, e)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertEqual(r.sent, 0)
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testApplicationFormRejectsUnknownChoiceBeforeTheFirstWrite() async throws {
        let (e, r) = try await board()
        r.useApplicationForm()
        try await submit("工号填 00042，部门填销售，存个草稿，别交", e)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(r.heading.stringValue, "")
        try await submit("工号填 00042，部门填研发，存个草稿，别交", e)
        XCTAssertEqual(r.saved?["title"], "00042")
        XCTAssertEqual(r.saved?["dept"], "研发")
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertEqual(r.sent, 0)
        XCTAssertEqual(r.saves, 1)
        try await submit("撤销表单填写", e)
        XCTAssertEqual(r.heading.stringValue, "")
        XCTAssertEqual(r.saved?["dept"], "研发")
        XCTAssertEqual(r.saves, 1)
    }

    func testUnregisteredAndBlurSubmittingFormsNeverReceiveFocusOrInput() async throws {
        let (e, r) = try await board()
        var cues = 0
        e.actuator.onCue = { _ in cues += 1; return 0 }
        for registered in [true, false] {
            r.submitsOnBlur = registered
            if !registered { e.actuator.formAdapter = nil }
            for instruction in ["标题填入「012」，别交", "保存草稿，别提交", "标题填入「012」，存个草稿，别交"] {
                try await submit(instruction, e)
                XCTAssertTrue(e.current.isEmpty, instruction)
                XCTAssertNotEqual(e.answer?.outcome, .done)
                XCTAssertEqual(e.notice?.kind, .attention)
            }
        }
        XCTAssertEqual(cues, 0)
        XCTAssertEqual(r.heading.stringValue, "")
        XCTAssertEqual(r.saves, 0)
        XCTAssertEqual(r.sent, 0)
    }

    func testMissingOrAmbiguousSaveIsDetectedBeforeAnyFieldIsTouched() async throws {
        let (e, r) = try await board()
        let extra = NSButton(title: "保存草稿", target: nil, action: nil)
        extra.frame = NSRect(x: 310, y: 165, width: 115, height: 25)
        r.window.contentView?.addSubview(extra)
        try await submit("标题填入「001」，存个草稿，别交", e)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(r.heading.stringValue, "")
        extra.removeFromSuperview()
        r.saveButton.isHidden = true
        try await submit("标题填入「001」，存个草稿，别交", e)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(r.heading.stringValue, "")
        XCTAssertEqual(r.saves, 0)
        XCTAssertEqual(r.sent, 0)
    }

    func testPlanChecksDirtyFieldsAndAutomaticSubmissionAgainAfterTheCue() async throws {
        for fault in 0..<3 {
            let (e, r) = try await board()
            var cues = 0
            e.actuator.onCue = { _ in
                cues += 1
                if cues == 2 {
                    if fault == 0 { r.body.string = "用户刚改过" }
                    if fault == 1 { r.submitsOnBlur = true }
                    if fault == 2 { r.window.makeFirstResponder(r.body) }
                }
                return 0
            }
            try await submit("标题填入「0001」，存个草稿，别交", e)
            XCTAssertEqual(cues, 2)
            XCTAssertEqual(r.heading.stringValue, "0001")
            XCTAssertEqual(r.saves, 0)
            XCTAssertEqual(r.sent, 0)
            XCTAssertNotEqual(e.answer?.outcome, .done)
            r.close()
        }
    }

    func testBilingualPlanVerifiesEachValueWithoutSending() async throws {
        let (e,r) = try await board()
        try await submit("标题填入周五聚餐，正文填入「你好，世界」", e)
        XCTAssertEqual(r.heading.stringValue, "周五聚餐", "\(e.steps) \(String(describing: e.notice))")
        XCTAssertEqual(r.body.string, "你好，世界")
        XCTAssertEqual(e.current.map(\.status), [.verified, .verified])
        try await submit("Fill Title with Tuesday; Body with “Hello, world!”", e)
        XCTAssertEqual(r.heading.stringValue,"Tuesday")
        XCTAssertEqual(r.body.string,"Hello, world!")
        XCTAssertEqual(e.current.map(\.status), [.verified, .verified])
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertEqual(r.sent,0)
        e.undo()
        for _ in 0..<200 where e.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(r.body.string, "你好，世界")
        XCTAssertEqual(r.heading.stringValue, "Tuesday")
    }

    func testRechecksTheWholeFormIfALaterEditResetsTheFirstField() async throws {
        let (engine, board) = try await board()
        var writes = 0
        engine.actuator.onCue = { _ in
            writes += 1
            if writes == 2 { board.heading.stringValue = "Reset by page" }
            return 0
        }
        try await submit("Fill Title with Draft; Body with Example", engine)
        XCTAssertEqual(board.heading.stringValue, "Reset by page")
        XCTAssertEqual(board.body.string, "", "The first field changed during the cue, so do not start the next write")
        XCTAssertEqual(engine.notice?.kind, .attention)
        XCTAssertFalse(engine.current.first?.undoable ?? true)
        XCTAssertEqual(board.sent, 0)
        XCTAssertEqual(writes, 2)
    }

    func testUndoFormRestoresOnlyTheMostRecentGroupIncludingUnicode() async throws {
        let (engine, board) = try await board()
        board.heading.stringValue = "会议 🌊"
        board.body.string = "正文\n下一行"
        try await submit("Fill Title with Tuesday; Body with Hello", engine)
        try await submit("Undo these fields", engine)
        XCTAssertEqual(board.heading.stringValue, "会议 🌊")
        XCTAssertEqual(board.body.string, "正文\n下一行")
        XCTAssertEqual(engine.current.map(\.status), [.verified, .verified])
        XCTAssertEqual(engine.steps.filter { $0.verb == "type" }.map(\.status), [.undone, .undone])
        try await submit("撤销表单填写", engine)
        XCTAssertTrue(engine.current.isEmpty)
        XCTAssertEqual(board.sent, 0)
    }

    func testUndoFormRefusesWholeGroupBeforeWritingIfAnEarlierValueChanged() async throws {
        let (engine, board) = try await board()
        try await submit("标题填入午餐，正文填入再见", engine)
        board.heading.stringValue = "手动改了"
        try await submit("撤销表单填写", engine)
        XCTAssertEqual(board.heading.stringValue, "手动改了")
        XCTAssertEqual(board.body.string, "再见")
        XCTAssertTrue(engine.current.isEmpty)
        XCTAssertEqual(engine.notice?.kind, .attention)
        XCTAssertEqual(engine.egressBytes, 0)
    }

    func testMissingAmbiguousOrProtectedFieldRejectsWholePlan() async throws {
        let (e,r) = try await board()
        for command in ["标题填入草稿，验证码填入12345", "Fill Title with first; Passport with second",
                        "标题填入甲，标题填入乙", "Fill title with ok; password with unsafe"] {
            try await submit(command,e)
            XCTAssertTrue(e.steps.isEmpty, command)
            XCTAssertEqual(r.heading.stringValue, "")
            XCTAssertEqual(r.secret.stringValue, "")
            XCTAssertNotNil(e.notice)
            XCTAssertFalse(e.notice?.needsModel == true)
        }
        r.body.setAccessibilityLabel("标题")
        try await submit("标题填入重复",e)
        XCTAssertEqual(r.heading.stringValue,"")
        XCTAssertEqual(r.body.string,"")
        XCTAssertTrue(e.steps.isEmpty)
    }

    private func waitForValue(_ e: TaskEngine, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<320 where e.busy && e.question == nil {
            try await Task.sleep(for: .milliseconds(8))
        }
        XCTAssertEqual(e.phase, .asking, file: file, line: line)
        XCTAssertEqual(e.question?.localValue, true, "\(String(describing:e.notice))", file: file, line: line)
        XCTAssertEqual(e.interaction, .form, file: file, line: line)
        XCTAssertTrue(e.current.isEmpty, file: file, line: line)
    }

    private func waitForCorrection(_ engine: TaskEngine) async throws -> UUID {
        for _ in 0..<250 where engine.busy && engine.question == nil { try await Task.sleep(for: .milliseconds(8)) }
        let q = try XCTUnwrap(engine.question, engine.notice?.text ?? "Missing local draft check")
        XCTAssertTrue(q.localCheck)
        XCTAssertTrue(engine.steps.isEmpty)
        XCTAssertEqual(engine.interaction, .form)
        XCTAssertEqual(engine.route, .local)
        return q.id
    }

    func testMisheardDraftCanBeDeclinedAndConfirmedOnce() async throws {
        let (e,r) = try await board()
        e.heard("标题田入通知正文田入明天见先不要提交")
        let old = try await waitForCorrection(e)
        XCTAssertEqual(r.heading.stringValue,"")
        XCTAssertEqual(r.body.string,"")
        e.heard("取消")
        XCTAssertNil(e.question)
        XCTAssertTrue(e.steps.isEmpty)
        e.heard("Send Title to Travel and Body to London, but do not submit.")
        let next = try await waitForCorrection(e)
        e.answerOption(1, questionID: old)
        XCTAssertEqual(e.question?.id, next)
        XCTAssertEqual(r.heading.stringValue,"")
        e.heard("Confirm fill.")
        for _ in 0..<300 where e.busy { try await Task.sleep(for:.milliseconds(8)) }
        XCTAssertEqual(r.heading.stringValue,"Travel")
        XCTAssertEqual(r.body.string,"London")
        XCTAssertEqual(e.current.map(\.status), [.verified,.verified])
        XCTAssertTrue(e.offersFormUndo)
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertEqual(r.sent,0)
        try await submit("Undo these fields",e)
        XCTAssertEqual(r.heading.stringValue,"")
        XCTAssertEqual(r.body.string,"")
    }

    func testChangedLaterFieldCancelsWholeCorrection() async throws {
        let (e,r)=try await board()
        e.heard("标题田入通知正文田入明天见先不要提交")
        let q=try await waitForCorrection(e)
        r.body.string="Already edited"
        e.answerOption(1, questionID:q)
        for _ in 0..<300 where e.busy { try await Task.sleep(for:.milliseconds(8)) }
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(r.heading.stringValue,"")
        XCTAssertEqual(r.body.string,"Already edited")
        XCTAssertEqual(e.notice?.kind,.attention)
        XCTAssertEqual(r.sent,0)
    }

    func testLocalMissingFieldCanBeAnsweredWithNoProviderAndUndone() async throws {
        let (e,r) = try await board()
        e.submit("Can you fill in my Title field?")
        try await waitForValue(e)
        let prompt = e.transcript
        e.heard("000045")
        for _ in 0..<300 where e.busy { try await Task.sleep(for: .milliseconds(8)) }
        XCTAssertEqual(r.heading.stringValue,"000045")
        XCTAssertEqual(e.transcript,prompt)
        XCTAssertEqual(e.current.map(\.status),[.verified])
        XCTAssertTrue(e.offersFormUndo)
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
        XCTAssertTrue(e.habits.isEmpty)
        XCTAssertEqual(r.sent,0)
        try await submit("撤销填写",e)
        XCTAssertEqual(r.heading.stringValue,"")
    }

    func testChangedContentsInvalidateTheRequestedField() async throws {
        let (e,r) = try await board()
        e.submit("填写标题，不要提交")
        try await waitForValue(e)
        r.heading.stringValue = "手动更新"
        try await submit("拒绝覆盖",e)
        XCTAssertEqual(r.heading.stringValue,"手动更新")
        XCTAssertEqual(e.notice?.kind,.attention)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(r.sent,0)
    }

    func testDuplicateRequestsAskForANumberThenAValueWithoutClicking() async throws {
        let (e,r) = try await board()
        r.body.setAccessibilityLabel("标题")
        try await submit("把标题填上。",e)
        XCTAssertEqual(e.numbers.map(\.title),["标题","标题"])
        XCTAssertEqual(e.interaction,.form)
        e.submit("2")
        try await waitForValue(e)
        XCTAssertTrue(e.numbers.isEmpty)
        XCTAssertTrue(e.steps.isEmpty)
        try await submit("直接填写这句",e)
        XCTAssertEqual(r.body.string,"直接填写这句")
        XCTAssertEqual(r.heading.stringValue,"")
        XCTAssertEqual(e.current.map(\.verb),["type"])
        XCTAssertEqual(r.sent,0)
    }

    func testShowFieldsNumbersAndEnglishPicking() async throws {
        let (e,r) = try await board()
        try await submit("Show fields",e)
        XCTAssertEqual(e.numbers.map(\.title), ["标题","正文"])
        try await submit("第二个", e)
        XCTAssertTrue(e.numbers.isEmpty)
        XCTAssertTrue(r.window.firstResponder === r.body, "\(e.steps) \(String(describing: e.notice))")
        try await submit("type Abc, Foo!", e)
        XCTAssertEqual(r.body.string,"Abc, Foo!")
        try await submit("显示编号",e)
        let item = try XCTUnwrap(e.numbers.first(where: { $0.title == "存草稿" }))
        try await submit("click number \(item.id)",e)
        XCTAssertEqual(r.status.stringValue,"已存：")
        XCTAssertEqual(e.current.first?.status,.verified)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
    }

    func testReadingNumbersDoesNotRevealOrActivateFields() async throws {
        let (e, board) = try await self.board()
        e.voice.muted = true
        board.heading.stringValue = "confidential entered text"
        board.secret.stringValue = "secret"
        try await submit("Show fields", e)
        try await submit("读出编号", e)
        XCTAssertEqual(e.numbers.map(\.title), ["标题","正文"])
        XCTAssertEqual(e.guideState?.readThrough, 2)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(board.sent, 0)
        try await submit("Read more numbers", e)
        XCTAssertEqual(e.guideState?.readThrough, 2)
        board.heading.setAccessibilityLabel("重命名")
        try await submit("Read numbers", e)
        XCTAssertNil(e.guideState)
        XCTAssertTrue(e.numbers.isEmpty)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.egressBytes,0)
    }

    func testAccessibilityActionsAreBoundToTheDisplayedNumberSet() async throws {
        let (e, r) = try await board()
        try await submit("Show numbers", e)
        let old = try XCTUnwrap(e.numbers.first(where: { $0.title == "发送" }))
        let status = try XCTUnwrap(e.accessibleStatus)
        XCTAssertTrue(status.text.contains("\(e.numbers.count)"))
        try await submit("Show numbers", e)
        e.chooseMarker(old)
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(e.steps.count,0)
        let current = try XCTUnwrap(e.numbers.first(where: { $0.title == "发送" }))
        XCTAssertNotEqual(old,current)
        e.chooseMarker(current)
        for _ in 0..<300 where e.confirmation == nil { try await Task.sleep(for:.milliseconds(8)) }
        let confirmation = try XCTUnwrap(e.confirmation)
        XCTAssertTrue(e.accessibleStatus?.text.contains(confirmation.title) == true)
        XCTAssertEqual(r.sent,0)
        e.answer(false)
        await e.pilot?.value
        XCTAssertEqual(r.sent,0)
    }

    func testAccessibleStatusDoesNotAnnounceLiveTokensOrTalkOverDictation() {
        let e = TaskEngine(support: nil)
        e.pose("done|First.")
        let first = e.accessibleStatus
        XCTAssertEqual(first?.text,"First.")
        e.phase = .answering
        e.answer?.text += " More."
        XCTAssertNil(e.accessibleStatus)
        e.phase = .idle
        XCTAssertEqual(e.accessibleStatus?.text,"First. More.")
        e.pose("done|First.")
        XCTAssertNotEqual(e.accessibleStatus,first)
        e.poseVoice(0.2)
        XCTAssertNil(e.accessibleStatus)
        e.muteMic()
    }

    func testConfirmationBindsExactBytesEvenWhenSwiftStringsCompareEqual() async throws {
        let (_, r) = try await board()
        r.window.makeFirstResponder(nil)
        r.heading.stringValue = "收件人 Å"
        let shot = await Scan.capture(getpid())
        let raw = try XCTUnwrap(shot.elements.firstIndex { $0.label == "标题" })
        let field = shot.refs[raw]
        let visible: String = try XCTUnwrap(AX.attr(field,kAXValueAttribute))
        var approval = Actuator.Approval(.current)
        approval.fields = [(field,visible)]
        XCTAssertTrue(approval.matches())
        let other = visible.utf8.elementsEqual("收件人 Å".utf8) ? "收件人 \u{212B}" : "收件人 Å"
        XCTAssertEqual(visible,other)
        XCTAssertFalse(visible.utf8.elementsEqual(other.utf8))
        approval.fields = [(field,other)]
        XCTAssertFalse(approval.matches())
        XCTAssertEqual(r.sent,0)
    }

    func testNumberOnSendAlwaysRequiresConfirmation() async throws {
        let (e, r) = try await board()
        try await submit("show numbers", e)
        let send = try XCTUnwrap(e.numbers.first(where: { $0.title == "发送" }))
        try await submit("点\(send.id)号", e)
        XCTAssertEqual(r.sent,0)
        XCTAssertNotNil(e.confirmation)
        e.answer(false)
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(r.sent,0)
    }

    func testNamedWalkthroughUpdatesOnePinAndNeverPostsInput() async throws {
        let (e,r) = try await board()
        var pins: [GuideTarget] = []
        e.onPoint = { pins.append($0); return true }
        try await submit("带我依次找到「标题」、「正文」和「发送」", e)
        let first = try XCTUnwrap(e.guideProgress)
        XCTAssertEqual(first.number,1)
        XCTAssertEqual(first.count,3)
        XCTAssertEqual(pins.last?.note,"标题")
        e.visitedGuideMarker(first.marker)
        for _ in 0..<400 where e.busy { try await Task.sleep(for:.milliseconds(6)) }
        XCTAssertEqual(pins.last?.note,"正文")
        e.visitedGuideMarker(first.marker)
        XCTAssertEqual(pins.count,2)
        try await submit("上一步", e)
        XCTAssertEqual(pins.last?.note,"标题")
        try await submit("Next step", e)
        try await submit("再指一次", e)
        XCTAssertEqual(e.guideProgress?.number,2)
        try await submit("下一步", e)
        XCTAssertEqual(pins.last?.note,"发送")
        try await submit("下一步", e)
        XCTAssertNil(e.guideProgress)
        XCTAssertFalse(e.context.walking)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(r.sent,0)
        XCTAssertEqual(e.egressBytes,0)
        XCTAssertTrue(r.heading.stringValue.isEmpty)
    }

    func testChangedDocumentAndStopRevokeTheEntireWalkthrough() async throws {
        let (e,r) = try await board()
        var pins: [GuideTarget] = []
        e.onPoint = { pins.append($0); return true }
        try await submit("依次指给我看：标题、发送",e)
        let id = try XCTUnwrap(e.guideProgress?.marker)
        r.window.title = "Different document"
        e.visitedGuideMarker(id)
        for _ in 0..<400 where e.busy { try await Task.sleep(for:.milliseconds(6)) }
        XCTAssertEqual(pins.count,1)
        XCTAssertNil(e.walk)
        XCTAssertFalse(e.context.walking)
        try await submit("依次指给我看：标题、发送",e)
        let last = try XCTUnwrap(e.guideProgress?.marker)
        e.stop()
        e.visitedGuideMarker(last)
        XCTAssertNil(e.walk)
        XCTAssertEqual(pins.count,2)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(r.sent,0)
    }

    func testPointOnlyAndNoCloud() async throws {
        let (e, r) = try await board()
        var title = ""
        e.onPoint = { target in title = target.note; return target.original.isUsable }
        try await submit("发送按钮在哪里？",e)
        XCTAssertEqual(title, "发送")
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(r.sent,0)
        try await submit("where is the Title field?",e)
        XCTAssertEqual(title,"Title")
        XCTAssertNil(e.confirmation)
    }

    func testGuidanceFollowsAWindowAndExpiresOnAChangedLabel() async throws {
        let (e, r) = try await board()
        var pin: GuideTarget?
        e.onPoint = { pin = $0; return true }
        try await submit("教我怎么点击发送", e)
        let target = try XCTUnwrap(pin)
        let original = try XCTUnwrap(target.currentFrame)
        XCTAssertEqual(target.directions, GuideLocation.bottomLeft.describe("发送"))
        XCTAssertEqual(e.notice?.text, target.directions)
        XCTAssertEqual(e.interaction, .guide)
        XCTAssertEqual(r.sent, 0)
        r.window.setFrameOrigin(NSPoint(x: r.window.frame.minX + 63, y: r.window.frame.minY + 37))
        let moved = try XCTUnwrap(target.currentFrame)
        XCTAssertEqual(moved.minX - original.minX, 63, accuracy: 0.5)
        XCTAssertEqual(moved.minY - original.minY, -37, accuracy: 0.5)
        let send = try XCTUnwrap(r.window.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.title == "发送" })
        send.title = "已发送"
        XCTAssertNil(target.currentFrame)
        try await submit("Fill Title with Tuesday", e)
        XCTAssertEqual(e.interaction, .auto)
        XCTAssertEqual(r.heading.stringValue, "Tuesday")
        XCTAssertEqual(r.sent, 0)
    }

    func testLearnAndActReachDifferentSurfaces() async throws {
        let (e, r) = try await board()
        var count = 0
        e.onPoint = { _ in count += 1; return true }
        try await submit("Show me how to click Send", e)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(e.surface, .receipt)
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(r.sent, 0)
        try await submit("click Send", e)
        XCTAssertEqual(e.surface, .approve)
        XCTAssertNotNil(e.confirmation)
        XCTAssertEqual(r.sent, 0)
        e.answer(false)
    }

    func testRenamedAndMovedTargetsInvalidateNumbers() async throws {
        let (e,r) = try await board()
        try await submit("显示输入框",e)
        r.window.setFrameOrigin(NSPoint(x: 230,y: 220))
        try await submit("点一号",e)
        XCTAssertEqual(e.notice?.kind,.attention)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertTrue(e.numbers.isEmpty)
        try await submit("显示输入框",e)
        r.heading.setAccessibilityLabel("不同字段")
        try await submit("click 1",e)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(e.notice?.kind,.attention)
    }

    #endif

    func testUnrelatedBigWindowIsNeverCaptured() {
        let frame = CGRect(x:-200,y:40,width:180,height:90)
        let other = WindowCapture.Candidate(pid:8, frame:CGRect(x:12,y:34,width:800,height:600),title:"Other",layer:0)
        let smaller = WindowCapture.Candidate(pid:8, frame:frame,title:"Active",layer:0)
        let behind = WindowCapture.Candidate(pid:12, frame:frame,title:"Active",layer:0)
        XCTAssertEqual(WindowCapture.match([other,smaller,behind],pid:8,frame:frame,title:"Active"),1)
        XCTAssertNil(WindowCapture.match([other,behind],pid:8,frame:frame,title:"Active"))
        XCTAssertNil(WindowCapture.match([smaller,smaller],pid:8,frame:frame,title:"Active"))
        let rect = WindowWords.screenRect(CGRect(x:0.1,y:0.7,width:0.2,height:0.1),in:frame)
        XCTAssertEqual(rect.minX, -182, accuracy:0.01)
        XCTAssertEqual(rect.minY, 58, accuracy:0.01)
    }

    #if DEBUG || FUYAO_DEV
    func testSelectionDriftDoesNotReplaceOtherText() async throws {
        let (e,r) = try await board()
        r.heading.stringValue = "ABCDE"
        r.window.makeFirstResponder(r.heading)
        let editor = try XCTUnwrap(r.heading.currentEditor())
        editor.selectedRange = NSRange(location:1,length:1)
        e.actuator.onCue = { _ in 0.10 }
        e.submit("type X")
        editor.selectedRange = NSRange(location:3,length:1)
        for _ in 0..<200 where e.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(r.heading.stringValue,"ABCDE")
        XCTAssertNotEqual(e.current.first?.status,.verified)
    }
    #endif
}
