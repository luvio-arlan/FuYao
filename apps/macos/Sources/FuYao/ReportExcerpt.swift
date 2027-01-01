import FuYaoKit
import SwiftUI

/// A single task or exception. The text may contain Markdown syntax,
/// identifiers or URLs. Preserve it exactly as it appeared in the file.
struct ReportExcerpt: View {
    let engine: TaskEngine
    let text: String
    let position: TaskEngine.ReportPosition
    @Environment(\.accessibilityReduceMotion) private var still

    private var title: String {
        L("第 \(position.index + 1) 条，共 \(position.count) 条", "\(position.index + 1) of \(position.count)")
    }

    var body: some View {
        let parts = text.split(separator: "\n",maxSplits:1).map(String.init)
        let numbered = !position.source && parts.first == title && parts.count == 2
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(verbatim: title).font(.fyCaption).monospacedDigit().foregroundStyle(Ink.quiet)
                    .contentTransition(still ? .identity : .numericText())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if position.count > 1 {
                    control("chevron.left", L("上一条", "Previous item"), .previous).disabled(position.index == 0)
                    control("chevron.right", L("下一条", "Next item"), .next).disabled(position.index + 1 >= position.count)
                }
                Button(position.source ? L("返回", "Back") : L("出处", "Source")) {
                    engine.moveReport(position.source ? .again : .source, at: position)
                }
                .font(.fyLabel).foregroundStyle(Ink.accent).buttonStyle(.plain)
                .padding(.horizontal, 5)
                .help(position.source ? L("回到这一条", "Return to item") : L("查看文件名和原文", "See the file and original text"))
            }
            .frame(height: 26)
            Text(verbatim: numbered ? parts[1] : text)
                .font(.fyBody).lineSpacing(4).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(still ? .identity : .opacity)
        }
        .padding(.top, -4)
        .animation(still ? nil : .easeOut(duration: 0.14), value: position)
    }

    private func control(_ icon: String, _ title: String, _ action: TaskEngine.ReportMovement) -> some View {
        Button { engine.moveReport(action, at: position) } label: {
            Image(systemName: icon).font(.system(size: 11, weight: .medium))
        }
        .buttonStyle(RoundButton(size: 26))
        .accessibilityLabel(title)
        .help(title)
    }
}
