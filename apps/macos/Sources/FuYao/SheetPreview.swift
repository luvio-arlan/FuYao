import FuYaoKit
import SwiftUI

/// Paging keeps multi-line cells whole. It also gives a spoken "next edits"
/// the same stable landing point as a click on the chevron.
struct SheetPosition {
    static let count = 5
    var page = 0
    var gaps = false
    var query = ""

    mutating func move(_ action: Guide, total: Int) {
        switch action {
        case .nextEdits: page = min(max(0, (total - 1) / Self.count), page + 1)
        case .previousEdits: page = max(0, page - 1)
        case .showDetails: self = SheetPosition()
        default: break
        }
        gaps = action == .showGaps
    }
}

struct SheetPreview: View {
    let review: SheetReview
    @Binding var position: SheetPosition
    @State private var expanded: String?

    private var rows: [SheetReport.Change] {
        let q = position.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return review.report.changes }
        return review.report.changes.filter {
            $0.cell.localizedCaseInsensitiveContains(q) || $0.value.localizedCaseInsensitiveContains(q)
                || $0.source?.localizedCaseInsensitiveContains(q) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "tablecells").foregroundStyle(Ink.success)
                Text(verbatim: review.target).lineLimit(1).truncationMode(.middle).help(review.target)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.quiet)
                Text(verbatim: review.report.sheet).lineLimit(1)
                Spacer(minLength: 4)
            }.font(.fyLabel).accessibilityElement(children: .combine)
            if let source = review.sourceCaption, let key = review.key {
                Text(L("从 \(source) 按「\(key)」匹配", "Matched by “\(key)” from \(source)"))
                    .font(.fyLabel).foregroundStyle(Ink.quiet).lineLimit(2).truncationMode(.middle)
            }
            if position.gaps { exceptions }
            else { changes }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: position.page) { expanded = nil }
        .onChange(of: position.query) { position.page = 0; expanded = nil }
    }

    @ViewBuilder private var changes: some View {
        let visible = rows
        let count = SheetPosition.count
        let page = min(position.page, max(0, (visible.count - 1) / count))
        let start = page * count, end = min(start + count, visible.count)
        if review.report.changes.count > 24 {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.quiet)
                TextField(L("查找单元格或内容", "Find a cell or value"), text: $position.query).textFieldStyle(.plain)
            }.font(.fyLabel).padding(9).background(Ink.wash, in: .rect(cornerRadius: 9))
        }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(L("位置", "Cell")).frame(width: 60, alignment: .leading)
                Text(L("新内容", "New value")).frame(maxWidth: .infinity, alignment: .leading)
                if review.source != nil { Text(L("来源", "From")).frame(width: 68, alignment: .leading) }
            }
            .font(.fyCaption).foregroundStyle(Ink.quiet).padding(.horizontal, 12).frame(height: 30)
            .background(Ink.wash)
            if visible.isEmpty { Text(L("没有匹配项", "No matches")).font(.fyBody).foregroundStyle(Ink.quiet).padding(14) }
            ForEach(visible[start..<end]) { edit in
                Ink.hair.frame(height: Layout.hairline)
                row(edit)
            }
        }
        .background(Ink.surface.opacity(0.64), in: .rect(cornerRadius: 10))
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.hair, lineWidth: Layout.hairline) }
        HStack(spacing: 6) {
            if review.report.stats.gapCount > 0 {
                Button(L("查看未填写项", "View skipped items")) { position.gaps = true }
                    .buttonStyle(.plain).foregroundStyle(Ink.accent)
            }
            Spacer(minLength: 3)
            if visible.count > count {
                Text("\(start + 1)–\(end) / \(visible.count)").font(.fyCaption.monospacedDigit()).foregroundStyle(Ink.quiet)
                Button { position.page = page - 1 } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(RoundButton(size: 26)).disabled(page == 0)
                    .accessibilityLabel(L("上一页明细", "Previous edits"))
                Button { position.page = page + 1 } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(RoundButton(size: 26)).disabled(end == visible.count)
                    .accessibilityLabel(L("下一页明细", "Next edits"))
            }
        }.font(.fyLabel)
    }

    private func row(_ edit: SheetReport.Change) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(edit.cell).foregroundStyle(Ink.text).frame(width: 60, alignment: .leading)
            let large = edit.value.count > 32 || edit.value.contains(where: \.isNewline)
            if large && expanded != edit.id {
                Button { expanded = edit.id } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: edit.value).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(Ink.quiet)
                    }.font(.fyBody).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHint(L("展开单元格", "Expand cell"))
            } else {
                Text(verbatim: edit.value).font(.fyBody).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if large {
                    Button { expanded = nil } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain).foregroundStyle(Ink.quiet).accessibilityLabel(L("收起单元格", "Collapse cell"))
                }
            }
            if review.source != nil {
                Text(edit.source ?? "—").foregroundStyle(Ink.quiet).frame(width: 68, alignment: .leading)
            }
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private var exceptions: some View {
        let lines = review.report.stats.locations
        return VStack(alignment: .leading, spacing: 11) {
            Button { position.gaps = false } label: {
                Label(L("返回填写内容", "Back to edits"), systemImage: "chevron.left")
            }.buttonStyle(.plain).foregroundStyle(Ink.accent).font(.fyLabel)
            if lines.isEmpty { Text(L("没有跳过的项目。", "Nothing was skipped.")).font(.fyBody) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Divider()
                Text(line.label).font(.fyLabel).foregroundStyle(Ink.quiet)
                Text(verbatim: line.sample).font(.fyBody.monospacedDigit()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
