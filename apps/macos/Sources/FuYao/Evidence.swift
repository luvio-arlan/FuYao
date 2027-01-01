import FuYaoKit
import SwiftUI

// 左边是结论，右边是原文，中间一根线。看哪个数字，线就连到它的出处。

struct Ends: PreferenceKey {
    struct Value: Equatable {
        var from: Anchor<CGRect>?
        var to: [Int: Anchor<CGRect>] = [:]
        var pane: Anchor<CGRect>?
    }

    static let defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let n = nextValue()
        value.from = n.from ?? value.from
        value.pane = n.pane ?? value.pane
        value.to.merge(n.to) { $1 }
    }
}

struct ReportLayout {
    let width: CGFloat
    let height: CGFloat
    var sourceHeight: CGFloat { min(134, max(80, height - 443)) }
    var contentHeight: CGFloat { max(250, height - 122 - (paired ? 0 : sourceHeight + 25)) }
    var paired: Bool { width >= 752 }
    var gap: CGFloat { 42 }
    var content: CGFloat { paired ? width - gap - min(252, width * 0.275) : width }
}

struct EvidenceView<Main: View>: View {
    let engine: TaskEngine
    @Bindable var ui: PanelState
    let layout: ReportLayout
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let main: Main

    var body: some View {
        Group {
            if layout.paired {
                HStack(alignment: .top, spacing: layout.gap) {
                    main.frame(width: layout.content, height: height, alignment: .topLeading)
                    SourcePane(engine: engine, focus: ui.focus).frame(height: height)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    main.frame(width: layout.content, height: height, alignment: .topLeading)
                    Divider()
                    SourcePane(engine: engine, focus: ui.focus).frame(height: layout.sourceHeight)
                }
            }
        }
        .overlayPreferenceValue(Ends.self) { e in
            GeometryReader { g in
                if layout.paired, let a = e.from, let p = e.pane {
                    let from = g[a], pane = g[p]
                    ForEach(e.to.sorted { $0.key < $1.key }, id: \.key) { _, t in
                        let r = g[t]
                        // 滚出视野的原文，线停在边缘，不画到外面去。
                        if r.midY > pane.minY - 4, r.midY < pane.maxY + 4, from.midY > 0, from.midY < height {
                            // 右边还有别的数字时，线先落到行底，沿分隔线走出表格，不从数字上穿过去。
                            let far = pane.minX - from.maxX > 80
                            Thread(from: far ? CGPoint(x: from.midX, y: from.maxY) : CGPoint(x: from.maxX + 3, y: from.midY),
                                   to: CGPoint(x: r.minX - 3, y: r.midY), rail: far ? from.midY + 25 : nil, exit: pane.minX - 40)
                                .stroke(Ink.accent, style: .init(lineWidth: 1.5, lineCap: .round))
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .unfurl, value: ui.focus)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct Thread: Shape {
    var from: CGPoint, to: CGPoint
    /// 沿着走的那条分隔线，以及离开它的位置。
    var rail: CGFloat?
    var exit: CGFloat = 0
    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { .init(from.animatableData, to.animatableData) }
        set { from.animatableData = newValue.first; to.animatableData = newValue.second }
    }

    func path(in _: CGRect) -> Path {
        var p = Path()
        p.move(to: from)
        if let rail {
            let r: CGFloat = max(0, min(7, rail - from.y))
            p.addLine(to: CGPoint(x: from.x, y: rail - r))
            p.addQuadCurve(to: CGPoint(x: from.x + r, y: rail), control: CGPoint(x: from.x, y: rail))
            p.addLine(to: CGPoint(x: exit, y: rail))
            let m = (exit + to.x) / 2
            p.addCurve(to: to, control1: CGPoint(x: m, y: rail), control2: CGPoint(x: m, y: to.y))
            return p
        }
        let bend = max(28, (to.x - from.x) * 0.5)
        p.addCurve(to: to, control1: CGPoint(x: to.x - bend, y: from.y), control2: CGPoint(x: to.x - bend * 0.55, y: to.y))
        return p
    }
}

/// 一屏只有一个主角。结论以金额收尾时，金额放大，其余退后。
struct Headline: View {
    let text: String

    var body: some View {
        let cut = text.hasSuffix("元") ? text.lastIndex(of: "，") : nil
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(cut.map { String(text[..<$0]) } ?? text).font(.system(size: 26, weight: .bold))
            if let cut {
                let n = text[text.index(after: cut)...].dropLast().trimmingCharacters(in: .whitespaces)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(n).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                    Text("元").font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(Ink.accent)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7).frame(height: 40, alignment: .bottomLeading)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

struct SourcePane: View {
    let engine: TaskEngine
    let focus: PanelState.Focus?

    private var file: Int? { focus?.refs.compactMap(\.file).first }
    private var lit: Set<Int> { Set(focus?.refs.filter { $0.file == file }.map(\.line) ?? []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let sources = engine.reportFiles
            if let file, sources.indices.contains(file) {
                let m = sources[file]
                let marked = lit
                HStack {
                    Text(verbatim:m.referenceName).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let row = marked.min() {
                        Text(L("第 \(row + 1) 行", "Line \(row + 1)")).font(.system(size: 11)).foregroundStyle(Ink.quiet).fixedSize()
                    }
                    Button { engine.openSource(m) } label: { Image(systemName: "arrow.up.forward").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(Ink.quiet).help(L("打开原文", "Open source file")).accessibilityLabel(L("打开原文", "Open source file"))
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(0..<m.lineCount, id: \.self) { i in
                                let on = marked.contains(i)
                                Text(verbatim: m.line(i) ?? "")
                                    .font(.system(size: 12)).lineSpacing(3)
                                    .foregroundStyle(on ? Ink.text : Ink.quiet)
                                    .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                                    .padding(.vertical, 3).padding(.horizontal, 8)
                                    .background(on ? Ink.tint : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                                    .anchorPreference(key: Ends.self, value: .bounds) { on ? .init(to: [i: $0]) : .init() }
                                    .id(i)
                            }
                        }
                    }
                    .contentMargins(.bottom,24,for:.scrollContent)
                    .contentMargins(.top,8,for:.scrollContent)
                    .scrollIndicators(.never)
                    .mask { VStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10); Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24) } }
                    .id(file)
                    .onAppear { show(proxy) }
                    .onChange(of: focus) { withAnimation(.unfurl) { show(proxy) } }
                }
                // 合并而不是覆盖：滚动区里各行的位置也要传上去。
                .transformAnchorPreference(key: Ends.self, value: .bounds) { $0.pane = $1 }
            } else if let r = focus?.refs.first {
                Text(L("这个数字来自你", "You provided this amount")).font(.system(size: 12, weight: .medium))
                Text(r.excerpt).font(.system(size: 13)).foregroundStyle(Ink.quiet)
                Spacer()
            } else {
                Text(L("原文没有提到", "Unspecified in the source")).font(.system(size: 12)).foregroundStyle(Ink.quiet)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func show(_ p: ScrollViewProxy) { if let l = lit.min() { p.scrollTo(l, anchor: .center) } }

}

// MARK: - 报价

struct QuoteTableView: View {
    let engine: TaskEngine
    @Bindable var ui: PanelState
    let table: QuoteTable
    let width: CGFloat
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var first: CGFloat { min(139, width * 0.35) }
    private var count: Int { table.columns.count }
    private var capacity: Int { max(1, Int((width - first) / 80)) }
    private var start: Int {
        let sorted = table.columns.firstIndex { $0.key == table.sortedBy } ?? 0
        let target = max(0, min(ui.quoteColumn ?? sorted, count - 1))
        return target / capacity * capacity
    }
    private var visible: Range<Int> { start..<min(start + capacity, count) }
    private var each: CGFloat { (width - first) / CGFloat(max(1, visible.count)) }

    private var rowCount: Int {
        let room = height - 153 - CGFloat(min(3,table.notes.count)) * 22
        return max(1, min(Self.shown(table), Int(room / 50)))
    }

    private func keepSelectionVisible() {
        guard start < count else { return }
        let key = ui.focus?.id.split(separator:".",maxSplits:1).last
        if let key, table.columns[visible].contains(where: { $0.key == key }) { return }
        if let r = table.rows.first, r.cells.indices.contains(start) { look(r.cells[start],r) }
    }

    private func sort(_ s: QuoteLens.Sort) {
        if engine.sortQuotes(s, from: table) { ui.detailTurn = engine.turn }
    }

    private func move(to i: Int) {
        guard table.columns.indices.contains(i), !engine.busy else { return }
        ui.filling = nil
        ui.quoteColumn = i
        if let r = table.rows.first, r.cells.indices.contains(i) { look(r.cells[i],r) }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            if width >= 510 || (capacity >= count && width >= 390) {
                HStack(spacing: 1) {
                    ForEach(QuoteLens.Sort.allCases, id: \.self) { s in
                        LensButton(title: s.phrase, on: table.lens.sort == s) { sort(s) }
                    }
                }.fixedSize().padding(.leading,-10)
            } else {
                DropMenu(title: L("排序方式", "Sort by")) {
                    QuoteLens.Sort.allCases.map { s in MenuItem(id: s, title: s.phrase, on: table.lens.sort == s) { sort(s) } }
                } label: { open in
                    HStack(spacing: 6) { Text(table.lens.sort.phrase).lineLimit(1); Chevron(open: open) }
                }
                .buttonStyle(PillButton()).fixedSize().padding(.leading, -10)
            }
            Spacer(minLength: 2)
            if capacity < count {
                Button { move(to:start - capacity) } label: { Image(systemName:"chevron.left") }
                    .buttonStyle(RoundButton(size:26)).disabled(start == 0)
                    .accessibilityLabel(L("上一组列", "Previous columns"))
                Text("\(start + 1)–\(visible.upperBound) / \(count)")
                    .foregroundStyle(Ink.quiet).monospacedDigit().lineLimit(1)
                    .accessibilityLabel(L("共 \(count) 列，显示第 \(start+1) 至 \(visible.upperBound) 列",
                                          "Columns \(start+1) through \(visible.upperBound) of \(count)"))
                Button { move(to:start + capacity) } label: { Image(systemName:"chevron.right") }
                    .buttonStyle(RoundButton(size:26)).disabled(visible.upperBound == count)
                    .accessibilityLabel(L("下一组列", "Next columns"))
            }
        }
        .font(.system(size:12, weight:.medium)).disabled(engine.busy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: table.detail).font(.system(size: 14)).foregroundStyle(Ink.quiet)
                .lineLimit(2).help(table.detail)
            toolbar.padding(.top, 14)
            header.padding(.top, 12)
            ScrollView { LazyVStack(spacing: 0) { ForEach(table.rows) { row($0) } } }
                .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
                .padding(.trailing, -8).contentMargins(.trailing, 8, for: .scrollContent)
                .frame(height:CGFloat(rowCount) * 50)
            FormulaLine(focus: ui.focus).padding(.top, 14)
            ReportNotes(notes: table.notes, tint: Ink.mark)
        }
        .animation(reduceMotion ? nil : .unfurl, value: table.lens)
        .onAppear { keepSelectionVisible() }
        .onChange(of: visible) { _,_ in keepSelectionVisible() }
        .onChange(of: capacity) { _,_ in
            ui.filling = nil
            if let key = ui.focus?.id.split(separator:".",maxSplits:1).last,
               let index = table.columns.firstIndex(where: { $0.key == key }) { ui.quoteColumn = index }
        }
    }

    private static func shown(_ t: QuoteTable) -> Int { min(t.rows.count, 6) }
    static func height(_ t: QuoteTable) -> CGFloat { max(295, CGFloat(shown(t)) * 50 + CGFloat(min(3,t.notes.count)) * 23 + 180) }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 0) {
            HStack(spacing:4) {
                Text(L("供应商", "Supplier"))
                if table.rows.count > rowCount {
                    Text(verbatim:"(\(table.rows.count))").font(.system(size:11)).monospacedDigit()
                }
            }.frame(width:first, alignment:.leading)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(L("共 \(table.rows.count) 家供应商", "\(table.rows.count) suppliers"))
            ForEach(table.columns[visible]) { col in
                VStack(alignment: .trailing, spacing: 2) {
                    Text(col.label).foregroundStyle(col.key == table.sortedBy ? Ink.text : Ink.quiet).fontWeight(col.key == table.sortedBy ? .semibold : .regular)
                    Text(col.detail.isEmpty ? " " : col.detail).font(.system(size: 10)).foregroundStyle(Ink.quiet)
                }
                .lineLimit(1).frame(width: each - 5, alignment: .trailing)
                .help([col.label,col.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                .padding(.leading,5)
            }
        }
        .font(.system(size: 12)).foregroundStyle(Ink.quiet)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Ink.hair.frame(height: 1) }
    }

    private func row(_ r: QuoteTable.Row) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(r.rank.map(String.init) ?? "?").font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(r.rank == 1 ? .white : r.rank == nil ? Ink.mark : Ink.quiet).frame(width: 22, height: 22)
                    .background(r.rank == 1 ? AnyShapeStyle(Ink.action) : AnyShapeStyle(r.rank == nil ? Ink.mark.opacity(0.1) : Ink.wash), in: .circle)
                Text(r.short).font(.system(size: 14, weight: r.rank == 1 ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8).help(r.supplier)
            }
            .frame(width: first, alignment: .leading)
            ForEach(r.cells.dropFirst(start).prefix(capacity)) { cell in
                value(cell, r).frame(width: each, alignment: .trailing)
            }
        }
        .frame(height: 50)
        .overlay(alignment: .bottom) { Ink.hair.opacity(0.7).frame(height: 1) }
    }

    @ViewBuilder private func value(_ cell: QuoteTable.Cell, _ r: QuoteTable.Row) -> some View {
        let id = "\(r.id).\(cell.key)"
        let on = ui.focus?.id == id, main = cell.key == table.sortedBy
        if ui.filling == id {
            FillField(name: r.supplier, unit: r.currency) { v in
                if let v {
                    guard engine.setShipping(v, for: r, from: table) else { return false }
                    ui.detailTurn = engine.turn
                }
                ui.filling = nil
                ui.focusField += 1
                return true
            }
        } else {
            Text(cell.text)
                .font(.system(size: 13.5, weight: main ? .semibold : .regular)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(cell.state == .pending ? Ink.mark : main || on ? Ink.text : Ink.text.opacity(0.78))
                .underline(cell.state == .user, pattern: .dot)
                .padding(.horizontal, 6).padding(.vertical, 5)
                .background(on ? Ink.tint : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                .anchorPreference(key: Ends.self, value: .bounds) { on ? .init(from: $0) : .init() }
                .padding(.trailing, -6)
                .contentShape(.rect)
                .onHover { if $0 { look(cell, r) } }
                .onTapGesture { look(cell, r); if !engine.busy, cell.key == "shipping" { ui.filling = id } }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { look(cell, r); if !engine.busy, cell.key == "shipping" { ui.filling = id } }
                .help(cell.key == "shipping" ? L("点一下，填写运费", "Enter shipping") : "\(label(cell.key)) · \(cell.text)")
                .accessibilityLabel("\(r.short) \(label(cell.key)) \(cell.text)")
        }
    }

    private func label(_ key: String) -> String { table.columns.first { $0.key == key }?.label ?? "" }

    private func look(_ cell: QuoteTable.Cell, _ r: QuoteTable.Row) {
        ui.focus = .init(id: "\(r.id).\(cell.key)", title: "\(r.short) \(label(cell.key))", refs: cell.refs, formula: cell.formula)
    }

}

struct FillField: View {
    let name: String
    let unit: String?
    let done: (String?) -> Bool
    @State private var text = ""
    @State private var invalid = false
    @FocusState private var on: Bool

    var body: some View {
        TextField(L("运费", "Shipping"), text: $text).textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit().font(.system(size: 13.5))
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(invalid ? Ink.mark : Ink.accent, lineWidth: 1.5) }
            .focused($on).onAppear { on = true }
            .onChange(of: text) { invalid = false }
            .onSubmit {
                if !done(text.isEmpty ? nil : text) {
                    invalid = true
                    AccessibilityNotification.Announcement(L("请核对运费金额和供应商。", "Check the shipping amount and supplier.")).post()
                }
            }
            .onExitCommand { _ = done(nil) }
            .accessibilityLabel(L("\(name)的运费", "Shipping for \(name)") + (unit.map { " \($0)" } ?? ""))
            .help(L("填写整单运费，如 12.50", "Enter shipping for the whole order, for example 12.50"))
    }
}

/// 当前数字是怎么来的。
struct FormulaLine: View {
    let focus: PanelState.Focus?

    var body: some View {
        if let f = focus {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(f.title).foregroundStyle(Ink.quiet)
                Text(f.formula ?? L("直接读自原文", "From the source")).monospacedDigit()
            }
            .font(.system(size: 12)).lineLimit(1)
            .contentTransition(.opacity)
        }
    }
}

private struct ReportNotes: View {
    let notes: [String]
    let tint: Color
    var body: some View {
        if !notes.isEmpty {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:5) {
                    ForEach(notes.indices, id:\.self) { i in
                        Text(verbatim: notes[i]).font(.system(size:12)).foregroundStyle(tint)
                            .fixedSize(horizontal: false, vertical:true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
            .frame(height:CGFloat(min(3,notes.count)) * 21)
            .padding(.top,6)
        }
    }
}

struct LensButton: View {
    let title: String
    let on: Bool
    let tap: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: tap) {
            Text(title).font(.system(size: 13, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Ink.accent : Ink.text.opacity(over ? 1 : 0.75))
                .lineLimit(1).padding(.horizontal, 10).frame(height: 28)
                .background(on ? Ink.tint : Ink.text.opacity(over ? 0.07 : 0), in: .capsule)
                .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { over = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - 待办

struct TodoListView: View {
    let engine: TaskEngine
    @Bindable var ui: PanelState
    let list: TodoList
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func group(_ g: TodoLens.Group) {
        if engine.groupTasks(g, from: list) { ui.detailTurn = engine.turn }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            if width > 464 {
                ForEach(TodoLens.Group.allCases, id: \.self) { g in
                    LensButton(title: g.phrase, on: list.lens.group == g) { group(g) }
                }
            } else {
                DropMenu(title: L("分组方式", "Group by")) {
                    TodoLens.Group.allCases.map { g in MenuItem(id: g, title: g.phrase, on: list.lens.group == g) { group(g) } }
                } label: { open in
                    HStack(spacing: 6) { Text(list.lens.group.phrase).lineLimit(1); Chevron(open: open) }
                }.buttonStyle(PillButton()).fixedSize()
            }
            Spacer(minLength:8)
            if !list.owners.isEmpty {
                let selected = list.lens.onlyOwners.first
                DropMenu(title: L("按负责人筛选", "Filter by owner")) {
                    @MainActor func pick(_ owner: String) { if engine.filterTasks(owner, from: list) { ui.detailTurn = engine.turn } }
                    return [MenuItem(id: "", title: L("所有人", "All owners"), on: selected == nil) { if let selected { pick(selected) } }]
                        + list.owners.enumerated().map { i, owner in MenuItem(id: owner, title: owner, on: owner == selected, apart: i == 0) { if owner != selected { pick(owner) } } }
                } label: { open in
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle")
                        Text(verbatim: selected ?? L("所有人", "All owners")).lineLimit(1).truncationMode(.middle)
                        Chevron(open: open)
                    }
                    .foregroundStyle(selected == nil ? Ink.quiet : Ink.accent)
                }
                .buttonStyle(PillButton())
                .help(L("按负责人筛选", "Filter by owner"))
            }
        }.font(.system(size:13)).disabled(engine.busy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(list.detail).font(.system(size: 14)).foregroundStyle(Ink.quiet).lineLimit(1)
            controls.padding(.top,14).padding(.leading,-10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list.groups) { g in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(g.title).font(.system(size: 13, weight: .semibold))
                            Text(g.detail).font(.system(size: 12)).foregroundStyle(Ink.quiet)
                        }
                        .padding(.top, 16).padding(.bottom, 4)
                        ForEach(g.items) { row($0) }
                    }
                }
                .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
            .contentMargins(.leading, 10, for: .scrollContent)
            .mask(alignment: .top) { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24) } }
            .padding(.leading, -10)
            ReportNotes(notes:list.notes, tint:Ink.quiet)
        }
        .animation(reduceMotion ? nil : .unfurl, value: list.lens)
    }

    private func row(_ i: TodoList.Item) -> some View {
        let on = ui.focus?.id == "t\(i.id)"
        let columns = width >= 436
        let layout = columns ? AnyLayout(HStackLayout(alignment:.firstTextBaseline, spacing:12)) : AnyLayout(VStackLayout(alignment:.leading, spacing:5))
        return layout {
            Text(verbatim:i.text).font(.system(size: 13.5)).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
            Text(i.owner ?? L("待确认", "Pending")).foregroundStyle(i.owner == nil ? Ink.mark : Ink.quiet).frame(width: columns ? 94 : nil, alignment: .leading)
            Text(i.due ?? L("待确认", "Pending")).foregroundStyle(i.due == nil ? Ink.mark : Ink.quiet).monospacedDigit().frame(width: columns ? 119 : nil, alignment: .trailing)
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 7).padding(.horizontal, 10)
        .background(on ? Ink.tint : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .anchorPreference(key: Ends.self, value: .bounds) { on ? .init(from: $0) : .init() }
        .padding(.leading, -10)
        .contentShape(.rect)
        .onHover { if $0 { ui.focus = .init(id: "t\(i.id)", title: i.text, refs: [i.source]) } }
        .onTapGesture { ui.focus = .init(id:"t\(i.id)",title:i.text,refs:[i.source]) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: L("查看来源", "Show source")) {
            ui.focus = .init(id: "t\(i.id)", title: i.text, refs: [i.source])
        }
    }
}
