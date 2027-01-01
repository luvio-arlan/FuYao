import FuYaoKit
import SwiftUI
import UniformTypeIdentifiers

/// 只属于界面的状态。
@MainActor
@Observable
final class PanelState {
    var draft = ""
    var focus: Focus?
    var dropping = false
    var showLedger = false
    var showResult = false
    var sheetPosition = SheetPosition()
    var quoteColumn: Int?
    var showFiles = false
    var filesTurn: Int?
    var detailTurn: Int?
    var hasDetail: Bool { showLedger || showResult || showFiles }
    var halt: () -> Void = {}

    func dismissDetail() {
        sheetPosition = SheetPosition()
        quoteColumn = nil
        showResult = false
        showLedger = false
        showFiles = false
        filesTurn = nil
        detailTurn = nil
        filling = nil
    }
    var filling: String?
    /// 唤起时标志从收拢到舒展。
    var unfurled = false
    var openSettings: () -> Void = {}
    var openModels: () -> Void = {}
    var attaching = false

    func startFresh() {
        draft = ""
        focus = nil
        filling = nil
        dismissDetail()
        compact = false
        (launch, returning) = (nil, false)
        focusField += 1
    }

    func attach(to engine: TaskEngine) {
        guard !attaching, !engine.busy else { return }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.prompt = L("添加", "Add")
        picker.message = L("添加文稿或表格。扶摇会保留原件。", "Choose documents or spreadsheets. Your originals are preserved.")
        picker.allowedContentTypes = ["txt","md","markdown","csv","tsv","text","log","pdf","docx","doc","rtf","xlsx"].compactMap { UTType(filenameExtension: $0) }
        attaching = true
        NSApp.activate()
        picker.begin { [weak self] response in
            guard let self else { return }
            self.attaching = false
            if response == .OK, engine.attach(picker.urls) { self.showFiles = true }
            self.expand()
        }
    }
    /// 收成一小条。
    var compact = false
    /// 刚发出去的一句话，正在收拢成小条。
    struct Launch: Equatable { let id = UUID(); let text: String; let at = Date() }
    var launch: Launch?
    /// 这一轮是打字交代的，办完把输入栏还给用户。
    var returning = false
    /// 回答正在屏幕中央显示，面板先不重复。
    var staged = false
    var expand: () -> Void = {}
    var grant: (Grant) -> Void = { _ in }
    var focusField = 0

    /// 正在查看来源的那个格子或那条待办。
    struct Focus: Equatable {
        var id: String
        var title: String
        var refs: [SourceRef]
        var formula: String?
    }
}

struct PanelView: View {
    let engine: TaskEngine
    @Bindable var ui: PanelState
    let panel: FloatingPanel
    let hide: () -> Void

    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var expired = false
    @State private var over = false
    private var editing: Bool { !ui.draft.isEmpty }
    private var reviewing: Bool { engine.confirmation != nil || engine.consent != nil }
    private var small: Bool { ui.compact && !editing && !ui.hasDetail }
    private var showsFiles: Bool { ui.showFiles && !engine.materials.isEmpty }
    private var wantsResult: Bool { ui.showResult && (engine.result != .none || engine.sheetReceipt != nil) }
    private var hasSurface: Bool {
        if reviewing || engine.question != nil || ui.showLedger || wantsResult || showsFiles { return true }
        guard !editing, engine.calling else { return false }
        if ui.staged, engine.surface == .answer { return false }
        // When the user speaks over a reply, show their words immediately.
        return !engine.hearing || (engine.surface != .answer && engine.surface != .search)
    }
    private var caption: Bool {
        if editing || hasSurface { return false }
        if engine.busy { return true }
        guard !ui.staged, let remark = engine.remark else { return false }
        return !expired || over || voiceOver || remark.loud || !engine.numbers.isEmpty
    }
    private var panelWidth: CGFloat {
        let goal: CGFloat = if wantsResult && engine.result != .none { 944 }
        else if ui.showLedger || wantsResult || engine.confirmation?.sheet != nil && ui.showResult { 538 }
        else if showsFiles || engine.question != nil || engine.answer?.blankCheck != nil { Layout.barWidth }
        else { Layout.barWidth }
        return min(goal, panel.viewport.limit.width)
    }

    var body: some View {
        let _ = Prefs.shared.language
        let animate: Animation? = still ? nil : .unfurl
        display
            .dropDestination(for: URL.self) { urls, _ in
                guard engine.attach(urls) else { return false }
                ui.showFiles = true
                ui.expand()
                return true
            } isTargeted: { ui.dropping = $0 }
            .foregroundStyle(Ink.text).tint(Ink.accent)
            .environment(\.locale, Prefs.shared.language.locale)
            .fixedSize()
            .padding(.top, FloatingPanel.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(animate, value: small)
            .animation(animate, value: hasSurface)
            .animation(animate, value: caption)
            .animation(animate, value: ui.hasDetail)
            .animation(animate, value: launching)
            .onChange(of: engine.busy) { _, busy in if !busy { handBack() } }
            .task(id: ui.launch?.id) {
                guard ui.launch != nil else { return }
                try? await Task.sleep(for: .seconds(LaunchView.seconds))
                guard !Task.isCancelled else { return }
                ui.launch = nil
                if !engine.busy { handBack() }
            }
            .onChange(of: voiceOver ? engine.accessibleStatus : nil) { _, update in
                guard let update, panel.isVisible else { return }
                AccessibilityNotification.Announcement(update.text).post()
            }
            .onChange(of: engine.micActive) { _, live in
                if ui.draft.isEmpty { ui.compact = live || engine.standing }
            }
            .onChange(of: engine.turn) { _, turn in
                // A voice command can request the file list in this very
                // turn. Only dismiss views belonging to a previous turn.
                if ui.filesTurn != turn && ui.detailTurn != turn { ui.dismissDetail() }
                expired = false
            }
            .onChange(of: engine.question?.id) { _, id in if id != nil { ui.dismissDetail() } }
            .onChange(of: engine.confirmation) { _, _ in ui.showResult = false }
            .onChange(of: engine.consent) { _, c in if c != nil { ui.dismissDetail() } }
            .onChange(of: engine.result) { _, r in ui.quoteColumn = nil; ui.focus = Self.opening(r, keep: ui.focus) }
            .onChange(of: engine.materials) { old, new in
                if new.isEmpty { ui.showFiles = false }
                else if new.count > old.count && !engine.busy && engine.turn == 0 { ui.showFiles = true }
            }
            .onChange(of: ui.compact) { _, value in if value { ui.dismissDetail() } }
            .task(id: Lingering(remark: engine.remark, held: ui.staged)) {
                expired = false
                guard !ui.staged, let r = engine.remark, !r.loud else { return }
                try? await Task.sleep(for: .seconds(engine.delivery == nil ? r.stay : 9))
                if !Task.isCancelled { expired = true }
            }
            .transaction { if still { $0.animation = nil } }
    }

    // A short answer has one line of controls. It must not displace a
    // question, warning, source list, approval or inspector.
    private var shortReply: CompactReply? {
        guard !editing, !ui.staged, !engine.hearing, !ui.hasDetail, !reviewing, engine.notice == nil, engine.surface == .answer,
              let answer = engine.answer, answer.unverified == 0, answer.reportPosition == nil,
              answer.outcome == .done || answer.outcome == .saying else { return nil }
        return CompactReply(answer.text, engine: engine, limit: panel.viewport.limit.width, complete: !engine.busy)
    }

    private struct Lingering: Equatable { let remark: TaskEngine.Remark?; let held: Bool }
    private var launching: Bool { ui.launch != nil && !reviewing && !editing && engine.question == nil && !engine.micActive && !ui.hasDetail }

    /// 打字交代的事办完了，输入栏回来，接着说下一句。
    private func handBack() {
        guard ui.returning, ui.launch == nil else { return }
        ui.returning = false
        if !engine.micActive { ui.compact = false }
    }

    private var surfaceHeight: CGFloat {
        let limit = max(128, panel.viewport.limit.height - 122)
        if !reviewing && !ui.hasDetail && (engine.surface == .answer || engine.surface == .search) {
            return min(limit, max(180, min(416, panel.viewport.limit.height * 0.48)))
        }
        return limit
    }

    private var display: some View {
        let limit = min(Layout.barWidth, panel.viewport.limit.width)
        let brief = shortReply
        let listening = ui.compact && !editing && engine.micActive
        return VStack(spacing: 7) {
            if launching, let launch = ui.launch {
                LaunchView(launch: launch, width: limit, caption: 132)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.12))))
            } else if listening {
                ListeningHead(engine: engine, ui: ui, showCaption: caption, limit: limit, brief: brief)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            } else if small && !hasSurface {
                if engine.busy && ui.returning {
                    WorkingHead(engine: engine, ui: ui, limit: limit)
                        .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.14)), removal: .opacity))
                } else if caption { SessionCaption(engine: engine, ui: ui, compact: true, limit: limit) }
                else { RestingMark(engine: engine, ui: ui) }
            } else if !reviewing || editing {
                InputBar(engine: engine, ui: ui, hide: hide)
                    .frame(width: limit)
                    .glass(Layout.barHeight / 2, milk: 0.96, lift: 0.78)
                    .transition(.asymmetric(insertion: .modifier(active: Stretch(k: 0.14), identity: Stretch(k: 1)).combined(with: .opacity), removal: .opacity))
            }

            if launching { EmptyView() }
            else if let brief {
                if !listening {
                    brief
                        .transition(.opacity.combined(with: .offset(y: -3)))
                }
            } else if hasSurface {
                BoundedScroll(limit: surfaceHeight) {
                    surface
                }.frame(width: panelWidth)
                    .glass(Layout.radius, milk: 0.96, lift: 0.86)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if caption && !small {
                SessionCaption(engine: engine, ui: ui, compact: false, limit: limit)
                    .transition(.opacity.combined(with: .offset(y: -3)))
            }
        }
        .overlay {
            if ui.dropping {
                RoundedRectangle(cornerRadius: Layout.radius).strokeBorder(Ink.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onHover { over = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { panel.fit($0) }
        .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { value in
            guard !small, !reviewing, value.startLocation.y < Layout.barHeight, ui.draft.isEmpty else { return }
            panel.drag(translation: value.translation)
        }.onEnded { _ in panel.drop() })
    }

    private var conclusion: String? {
        guard !ui.showLedger, engine.sheetReceipt == nil else { return nil }
        return switch engine.result {
        case .none: nil
        case .quotes(let t): t.headline
        case .todos(let l): l.headline
        }
    }

    @ViewBuilder private var surface: some View {
        if let k = engine.confirmation {
            ConfirmView(engine: engine, confirm: k, expanded: $ui.showResult, position: $ui.sheetPosition).padding(18)
        } else if let c = engine.consent {
            if let search = c.search { ConfirmSearch(engine: engine, search: search).padding(18) }
            else { ConsentView(engine: engine, consent: c).padding(18) }
        } else if ui.showLedger || wantsResult {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    // 结论就是标题，不再另起一行「详细结果」。
                    if let conclusion { Headline(text: conclusion) }
                    else { Text(ui.showLedger ? L("操作记录", "Activity") : L("填好的内容", "Changes")).font(.fyHeading) }
                    Spacer()
                    Button { ui.dismissDetail() } label: { Image(systemName: "xmark").font(.fyCaption) }
                        .buttonStyle(RoundButton(size: 28)).accessibilityLabel(L("收起", "Collapse"))
                }
                if ui.showLedger { StepList(engine: engine, steps: engine.steps) }
                else if let sheet = engine.sheetReceipt { SheetPreview(review: sheet, position: $ui.sheetPosition) }
                else {
                    let layout = ReportLayout(width: panelWidth - 32, height: surfaceHeight)
                    switch engine.result {
                    case .none: EmptyView()
                    case .quotes(let t):
                        let height = min(layout.contentHeight, QuoteTableView.height(t))
                        EvidenceView(engine: engine, ui: ui, layout: layout, height: height) {
                            QuoteTableView(engine: engine, ui: ui, table: t, width: layout.content, height: height)
                        }
                    case .todos(let l):
                        EvidenceView(engine: engine, ui: ui, layout: layout, height: min(layout.contentHeight,372)) {
                            TodoListView(engine: engine, ui: ui, list: l, width: layout.content)
                        }
                    }
                    if let issue = engine.notice, issue.kind == .attention {
                        Text(verbatim: issue.text).font(.fyCaption).foregroundStyle(Ink.mark)
                    }
                }
                Footer(engine: engine, ui: ui, compact: panelWidth < 412)
            }.padding(.horizontal, 16).padding(.top, 10)
        } else if showsFiles {
            HStack(spacing: 6) {
                MaterialStrip(engine: engine)
                Button { ui.attach(to: engine) } label: { Image(systemName: "plus") }
                    .buttonStyle(RoundButton(size: 28)).accessibilityLabel(L("添加文件", "Attach files"))
            }.padding(8)
            if let n = engine.notice, n.kind == .attention {
                NoticeView(engine: engine, notice: n, settings: ui.openModels, grant: ui.grant).padding(12)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if let n = engine.notice {
                    NoticeView(engine: engine, notice: n, settings: ui.openModels, grant: ui.grant)
                }
                if let q = engine.question { QuestionView(engine: engine, question: q) }
                else if !engine.webResults.isEmpty || engine.answer != nil {
                    ReplyView(engine: engine, ui: ui)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, engine.question?.localCheck == true ? 9 : 17)
        }
    }

    /// 结果一出现就指着最关键的数字，溯源之线从第一眼就在。
    private static func opening(_ r: TaskEngine.Result, keep: PanelState.Focus?) -> PanelState.Focus? {
        switch r {
        case .none: return nil
        case .quotes(let t):
            guard let row = t.rows.first, let cell = row.cells.first(where: { $0.key == t.sortedBy }) else { return nil }
            return .init(id: "\(row.id).\(cell.key)", title: "\(row.short) \(t.columns.first { $0.key == cell.key }?.label ?? "")", refs: cell.refs, formula: cell.formula)
        case .todos(let l):
            guard let i = l.groups.first?.items.first else { return nil }
            return .init(id: "t\(i.id)", title: i.text, refs: [i.source])
        }
    }
}

/// 输入栏从一朵花的宽度长出来。
private struct Stretch: ViewModifier {
    let k: CGFloat
    func body(content: Content) -> some View { content.scaleEffect(x: k, y: 0.8 + 0.2 * k, anchor: .top) }
}

/// 模型说的话，或者它正在做什么。
struct SayingView: View {
    let engine: TaskEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let r = engine.recalled, engine.phase == .working {
                Text(L("使用常用操作「\(r)」", "Using saved workflow “\(r)”")).font(.system(size: 14)).foregroundStyle(Ink.quiet)
            }
            if let a = engine.answer, !a.text.isEmpty {
                if let check = a.blankCheck {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(verbatim: check.heading).font(.system(size: 15, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        if check.result.count > 0 {
                            Text(verbatim: check.ranges)
                                .font(.system(size: 13, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(3)
                        }
                        Text(verbatim: check.caption).font(.fyCaption).foregroundStyle(Ink.quiet)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: a.text))
                } else if let summary = a.webSummary {
                    CitedAnswer(summary: summary, engine: engine)
                } else if let position = a.reportPosition {
                    ReportExcerpt(engine: engine, text: a.text, position: position)
                } else if a.reportAnswer {
                    Text(verbatim: a.text).font(.fyBody).lineSpacing(4).textSelection(.enabled)
                } else { Prose(text: a.text) }
                if a.unverified > 0 { Text(L("有 \(a.unverified) 步没看到结果，请看一眼。", "\(a.unverified) unverified steps. Please review.")).font(.system(size: 13)).foregroundStyle(Ink.mark) }
            } else if let w = waiting {
                Text(w).font(.system(size: 14)).foregroundStyle(Ink.quiet).contentTransition(.opacity)
            }
        }
        .animation(.swift, value: engine.phase)
        // The answer view has been mounted/updated. This is not a display
        // refresh timestamp or proof that a person saw the conclusion.
        .onChange(of: engine.report?.goalVerified == nil ? nil : engine.turn, initial: true) { _, turn in
            if turn != nil, let a = engine.answer, !a.text.isEmpty, a.outcome != .saying {
                engine.ledger.answerView(a.outcome)
            }
        }
    }

    private var waiting: String? {
        switch engine.phase {
        case .looking where engine.interaction == .web: L("正在搜索公开资料…", "Searching public sources…")
        case .looking: engine.interaction == .ask ? L("正在准备回答…", "Preparing an answer…") : L("正在查看窗口…", "Reading the window…")
        case .planning: L("正在准备操作…", "Preparing steps…")
        case .thinking where engine.route == .local: L("正在检查空白…", "Checking blank cells…")
        case .thinking: engine.models.active.map { p in L("\(p.short) 正在思考…", "Waiting for \(p.short)…") }
        default: nil
        }
    }
}

/// 一段回答。标题、列表和行内强调认得出来就够了，不做成网页。
struct Prose: View {
    let text: String
    var body: some View {
        // One scroll container belongs to the panel. Keep stable lines
        // intact while text is streaming into the last paragraph.
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: true).enumerated()), id: \.offset) { _, line in
                ProseLine(source: String(line)).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

private struct ProseLine: View, Equatable {
    let source: String

    var body: some View {
        let s = source
        let t = s.trimmingCharacters(in: .whitespaces)
        if let h = t.firstMatch(of: #/^#{1,4}\s+(.+)$/#) {
            Text(rich(String(h.1))).font(.system(size: 16, weight: .semibold)).padding(.top, 4)
        } else if let b = t.firstMatch(of: #/^(?:[-*•]|(\d+)[.、])\s+(.+)$/#) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(b.1.map { "\($0)." } ?? "•").foregroundStyle(Ink.quiet).monospacedDigit()
                Text(rich(String(b.2)))
            }
            .font(.system(size: 15)).lineSpacing(4)
        } else {
            Text(rich(t)).font(.system(size: 15)).lineSpacing(4)
        }
    }

    private func rich(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        // 链接只显示文字：回答里的网址可能是屏幕内容带进来的，不让人顺手点开。
        for r in a.runs where r.link != nil { a[r.range].link = nil }
        return a
    }
}

/// Only task-scoped consent is prominent. Screenshots and attachments cannot
/// gain standing approval from the model selector or a command suggested by a model.
struct ConsentView: View {
    let engine: TaskEngine
    let consent: TaskEngine.Consent
    @State private var enlarge = false
    /// 附件每次都单独问，不给长期许可。
    private var standing: Bool { consent.files.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                if let p = engine.models.active { VendorTile(id: p.onDevice ? "qwen" : p.id, size: 38) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("发给 \(consent.name)？", "Send to \(consent.name)?"))
                        .font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(consent.model + " · " + consent.host).font(.fyCaption).foregroundStyle(Ink.quiet)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(consent.host)
                }
                Spacer(minLength: 0)
            }
            // 要发什么，一样一枚，扫一眼就清楚。
            Wrap(spacing: 6) {
                chip("text.bubble", consent.notes ? L("你说的话和自定义指令", "Your words and instructions") : L("你说的话", "Your words"))
                if consent.history { chip("clock", L("之前的对话", "Earlier messages")) }
                if consent.screen { chip("macwindow", L("窗口文字", "Window text") + (consent.windows.isEmpty ? "" : " · " + consent.windows.joined(separator: " / "))) }
                if consent.image { chip("photo", L("窗口截图", "Window capture")) }
                ForEach(consent.files, id: \.self) { file in chip("doc.text", file) }
            }
            if consent.image, let bytes = consent.preview, let image = NSImage(data: bytes) {
                Button { withAnimation(.unfurl) { enlarge.toggle() } } label: {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: enlarge ? 360 : 146)
                        .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.hair, lineWidth: Layout.hairline) }
                }.buttonStyle(Press()).accessibilityLabel(L("查看实际发送的窗口截图", "Inspect the capture to be shared"))
            }
            if consent.image || !consent.masked.isEmpty {
                Text(consent.image ? L("发之前看一眼图里有没有私密信息。", "Check the image for anything private before sending.")
                    : L("已遮住：", "Hidden: ") + consent.masked.joined(separator: L("、", ", ")))
                    .font(.fyNote).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            }
            // 问一次就够：主按钮就是「以后不再问」，只想放行这一回的选旁边那个。
            HStack(spacing: 6) {
                if standing {
                    Button(consent.image ? L("允许看窗口", "Allow viewing") : L("允许", "Allow")) { engine.reply(.always) }
                        .buttonStyle(PillButton(kind: .primary)).keyboardShortcut(.return, modifiers: .command)
                    Button(L("仅这次", "Just once")) { engine.reply(.once) }.buttonStyle(PillButton(kind: .soft))
                } else {
                    Button(L("发送", "Send")) { engine.reply(.once) }
                        .buttonStyle(PillButton(kind: .primary)).keyboardShortcut(.return, modifiers: .command)
                }
                if consent.canAskWithoutContext {
                    Button(L("只发问题", "Question only")) { engine.reply(.wordsOnly) }.buttonStyle(PillButton(kind: .quiet))
                }
                Spacer(minLength: 0)
                Button(L("不发送", "Don’t send")) { engine.stop() }.buttonStyle(PillButton(kind: .quiet))
            }
            if standing {
                Text(consent.image
                    ? L("允许后，需要时会把正在操作的窗口画面发给它，不再逐张问。设置里随时能收回。", "It can then view the window you’re working in without asking each time. Revoke it any time in Settings.")
                    : L("允许后就不再问了，附件除外。设置里随时能收回。", "It won’t ask again, except for attachments. Revoke it any time in Settings."))
                    .font(.fyNote).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("外发许可", "Sharing permission"))
    }

    private func chip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11.5)).foregroundStyle(Ink.quiet).accessibilityHidden(true)
            Text(text).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 10).frame(height: 27).frame(maxWidth: 330).fixedSize(horizontal: true, vertical: true)
        .background(Ink.text.opacity(0.055), in: .rect(cornerRadius: 8, style: .continuous)).help(text)
    }
}

struct MaterialStrip: View {
    let engine: TaskEngine

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(engine.materials) { m in
                    HStack(spacing: 6) {
                        Image(systemName: ["xlsx","csv","tsv"].contains(m.url.pathExtension.lowercased()) ? "tablecells" : "doc.text")
                            .font(.fyCaption).foregroundStyle(Ink.quiet).accessibilityHidden(true)
                        Text(m.name).font(.fyCaption).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 200).help(m.name)
                        Button { engine.remove(m) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                .frame(width: 23, height: 24).contentShape(.rect)
                        }
                        .buttonStyle(.plain).foregroundStyle(Ink.quiet)
                        .help(L("移除附件", "Remove attachment")).accessibilityLabel(L("移除 \(m.name)", "Remove \(m.name)"))
                        .disabled(engine.busy)
                    }
                    .padding(.leading, 10).padding(.trailing, 3).frame(height: 30)
                    .background(Ink.wash, in: .rect(cornerRadius: 9))
                }
            }
        }.scrollBounceBehavior(.basedOnSize)
    }
}

/// 回车之前就把理解摆出来；应用可以就地换掉。
extension QuoteLens.Sort {
    /// 界面上的每个开关都对应一句说得出口的话。
    var phrase: String {
        switch self {
        case .unitPrice: L("按单价排", "Unit price")
        case .goods: L("按货款排", "Subtotal")
        case .shipping: L("按运费排", "Shipping")
        case .landed: L("按含税到手价排", "Delivered total")
        }
    }
}

extension TodoLens.Group {
    var phrase: String {
        switch self {
        case .meeting: L("按会议分组", "By meeting")
        case .owner: L("按负责人分组", "By owner")
        case .due: L("按截止日期排", "By due date")
        }
    }
}

struct AppIcon: View {
    let id: String?
    let engine: TaskEngine
    var size: CGFloat = 28

    var body: some View {
        if let id, let u = engine.apps[id]?.url {
            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

// MARK: - 说明、确认、步骤

struct NoticeView: View {
    let engine: TaskEngine
    let notice: TaskEngine.Notice
    let settings: () -> Void
    let grant: (Grant) -> Void

    private var acts: Bool { notice.undo != nil || notice.access != nil || notice.planLimit || notice.needsModel || notice.offersSample != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if notice.kind == .attention {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 15)).foregroundStyle(Ink.mark).accessibilityLabel(L("注意", "Attention"))
                }
                Text(notice.text).font(.system(size: 14)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            if acts {
                HStack(spacing: 8) {
                    if let id = notice.undo { Button(L("撤销这一步", "Undo step")) { engine.undo(id) }.buttonStyle(PillButton(kind: .primary)) }
                    if let a = notice.access { Button(L("去允许", "Set up access")) { grant(.control(a)) }.buttonStyle(PillButton(kind: .primary)) }
                    if notice.needsModel { Button(engine.models.active == nil ? L("选一个模型", "Choose a model") : L("模型设置", "Models"), action: settings).buttonStyle(PillButton(kind: .primary)) }
                    if let s = notice.offersSample { Button(L("试用示例", "Try example")) { Samples.use(s, engine) }.buttonStyle(PillButton(kind: .primary)) }
                    if notice.planLimit { PlanUsage().font(.fyLabel) }
                }
            }
        }
    }
}

struct ConfirmView: View {
    let engine: TaskEngine
    let confirm: TaskEngine.Confirmation
    @Binding var expanded: Bool
    @Binding var position: SheetPosition

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(confirm.title).font(.fyHeading)
                .fixedSize(horizontal: false, vertical: true)
            if let sheet = confirm.sheet {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "tablecells").foregroundStyle(Ink.success)
                        Text(confirm.detail).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(expanded ? L("收起", "Hide") : L("查看建议", "View edits")).foregroundStyle(Ink.accent)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(Ink.accent).font(.fyCaption)
                    }.font(.fyLabel).frame(minHeight: 24).contentShape(.rect)
                }.buttonStyle(.plain).help(sheet.destination.path)
                if expanded { SheetPreview(review: sheet, position: $position) }
            } else if !confirm.items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(confirm.items.enumerated()), id: \.offset) { _, item in
                        Text(item).font(.fyBody).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            if confirm.sheet == nil {
                Text(confirm.detail).font(.fyLabel).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(confirm.action) { engine.answer(true) }.buttonStyle(PillButton(kind: confirm.destructive ? .danger : .primary)).keyboardShortcut(.return, modifiers: .command)
                Button(L("取消", "Cancel")) { engine.answer(false) }.buttonStyle(PillButton(kind: .quiet))
            }.padding(.top, 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("需要你确认", "Confirmation required"))
    }
}

struct StepList: View {
    let engine: TaskEngine
    let steps: [TaskEngine.Step]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(steps) { s in
                    HStack(spacing: 12) {
                        if let id = s.appId, engine.apps[id] != nil { AppIcon(id: id, engine: engine) } else {
                            Image(systemName: Self.icons[s.verb] ?? "doc.text").font(.system(size: 15)).foregroundStyle(Ink.quiet).frame(width: 28)
                        }
                        Text(s.title).font(.system(size: 15)).lineLimit(1)
                        Spacer(minLength: 12)
                        Text(line(s)).font(.system(size: 13)).monospacedDigit().foregroundStyle(loud(s) ? Ink.mark : Ink.quiet).lineLimit(1)
                        StatusGlyph(status: s.status)
                    }
                    .frame(height: 46)
                    .overlay(alignment: .bottom) { if s.id != steps.last?.id { Ink.hair.frame(height: 1).padding(.leading, 40) } }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
        .frame(height: min(CGFloat(steps.count) * 46, 330))
    }

    private static let icons = [
        "trash": "trash", "undo": "arrow.uturn.backward", "click": "cursorarrow.click.2", "type": "character.cursor.ibeam",
        "press_key": "keyboard", "quit_app": "power", "scroll": "arrow.up.and.down", "invoke_menu": "filemenu.and.selection", "launch_url": "globe",
        "arrange_window": "macwindow",
    ]

    private func loud(_ s: TaskEngine.Step) -> Bool { s.status == .review || s.status == .failed }

    private func line(_ s: TaskEngine.Step) -> String {
        let took = s.elapsed.flatMap { $0 < 1000 ? nil : L(String(format: "%.1f 秒", $0 / 1000), String(format: "%.1f s", $0 / 1000)) } ?? ""
        return switch s.status {
        case .waiting: L("等你确认", "Awaiting confirmation")
        case .running: L("正在执行", "Working")
        case .verified: [s.note.isEmpty ? L("已核实", "Verified") : s.note, took].filter { !$0.isEmpty }.joined(separator: " · ")
        case .review: s.blockedClick ? s.note : s.note + L("，请核对", " · Check result")
        case .failed, .stopped: s.note
        case .undone: L("已撤销", "Undone")
        }
    }
}

struct StatusGlyph: View {
    let status: TaskEngine.Status
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Group {
            switch status {
            case .waiting: Image(systemName: "circle.dotted")
            case .running: Image(systemName: "circle.dashed").foregroundStyle(Ink.accent).symbolEffect(.rotate, isActive: !still)
            case .verified: Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.accent)
            case .review: Image(systemName: "eye").foregroundStyle(Ink.mark)
            case .failed: Image(systemName: "exclamationmark").fontWeight(.bold).foregroundStyle(Ink.mark)
            case .stopped: Image(systemName: "minus").foregroundStyle(Ink.quiet)
            case .undone: Image(systemName: "arrow.uturn.backward").foregroundStyle(Ink.quiet)
            }
        }
        .font(.system(size: 15)).frame(width: 18)
        .contentTransition(.symbolEffect(.replace))
        .accessibilityHidden(true)
    }
}

/// 页脚只说能被核实的话。
struct Footer: View {
    let engine: TaskEngine
    @Bindable var ui: PanelState
    var compact = false

    private var saved: TaskEngine.Step? { engine.steps.last { $0.verb == "save" && $0.status != .undone } }

    var body: some View {
        HStack(spacing: 4) {
            Button { ui.showLedger.toggle() } label: { Text(ui.showLedger ? trust : L("操作记录", "Activity")).font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.quiet).lineLimit(2).multilineTextAlignment(.leading) }
                .buttonStyle(.plain)
                .disabled(engine.steps.isEmpty)
                .help(ui.showLedger ? L("回到结果", "Back to results") : trust)
            Spacer(minLength: 8)
            if let a = engine.answer, !a.text.isEmpty, engine.phase == .idle {
                Button(L("复制", "Copy")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a.text, forType: .string) }.buttonStyle(PillButton())
            }
            if engine.confirmation == nil {
                if let step = engine.undoStep {
                    if compact {
                        Button { engine.undo(step) } label: { Image(systemName:"arrow.uturn.backward") }
                            .buttonStyle(RoundButton(size:28)).accessibilityLabel(L("撤销","Undo")).help(L("撤销","Undo"))
                    } else {
                        Button(L("撤销", "Undo")) { engine.undo(step) }.buttonStyle(PillButton())
                    }
                }
                if let u = engine.delivery {
                    if compact {
                        Button { engine.openDelivery(reveal: true) } label: { Image(systemName:"folder") }
                            .buttonStyle(RoundButton(size:28)).accessibilityLabel(L("在访达中显示","Show in Finder")).help(L("在访达中显示","Show in Finder"))
                    } else {
                        Button(L("在访达中显示", "Show in Finder")) { engine.openDelivery(reveal: true) }.buttonStyle(PillButton())
                    }
                    Button(u.pathExtension == "xlsx" || u.pathExtension == "csv" ? L("打开表格", "Open sheet") : L("打开文稿", "Open file")) { engine.openDelivery() }.buttonStyle(PillButton(kind: .primary))
                }
            }
        }
        .frame(height: 52)
    }

    private var trust: String {
        var parts: [String] = []
        let ok = engine.current.filter { $0.status == .verified }.count
        let review = engine.current.filter { $0.status == .review }.count
        if ok > 0 { parts.append(L("\(ok) 步做到了", "\(ok) verified")) }
        if review > 0 { parts.append(L("\(review) 步请看一眼", "\(review) to review")) }
        if saved?.status == .verified, !engine.materials.isEmpty { parts.append(L("原件未改动", "Originals intact")) }
        if engine.steps.contains(where: { $0.verb == "launch_url" }) { parts.append(L("已交给浏览器", "URL sent to browser")) }
        let bytes = engine.egressBytes
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        if bytes == 0 { parts.append(L("未外发", "Nothing sent")) }
        else { parts.append(L("发出 \(size)", "\(size) sent")) }
        return parts.joined(separator: " · ")
    }
}

/// 随应用附带的示例材料，复制到临时位置后使用。
@MainActor
enum Samples {
    static func use(_ s: TaskEngine.Sample, _ engine: TaskEngine) {
        let folder = AppLanguage.usesEnglish ? "Samples/en" : "Samples"
        guard let src = Bundle.main.resourceURL?.appending(path: "\(folder)/\(s.rawValue)") else { return }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: L("扶摇示例-", "FuYao-") + UUID().uuidString.prefix(6))
        do { try fm.copyItem(at: src, to: dir) } catch { NSSound.beep(); return }
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty, engine.materials.isEmpty, engine.attach(files) else { return }
        engine.submit(s == .quotes ? L("把这三份供应商报价放到一张表里，按单价排", "Compare the supplier quotes by unit price")
                                   : L("把这三份会议记录里的待办合到一份新文稿", "Extract action items from the meeting notes"))
    }
}
