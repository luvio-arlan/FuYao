import FuYaoKit
import SwiftUI

/// All options remain in speaking order. A short answer can stay on one
/// line, while names and longer model questions get their full width.
struct QuestionView: View {
    let engine: TaskEngine
    let question: TaskEngine.Question

    var body: some View {
        if question.localCheck {
            HStack(spacing: 10) {
                Text(verbatim: question.text).font(.fyBody.weight(.medium))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button(L("确认", "Confirm")) { engine.answerOption(1, questionID: question.id) }
                    .buttonStyle(PillButton(kind: .soft)).fixedSize()
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityHint(Text(verbatim: question.text))
            }
        } else {
            choices
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 4) {
                Text(verbatim: question.text).font(.system(size: 15, weight: .semibold))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if question.pages > 1 {
                    Spacer(minLength: 2)
                    page(-1)
                    Text("\(question.page + 1)/\(question.pages)").font(.fyCaption.monospacedDigit())
                        .foregroundStyle(Ink.quiet).fixedSize()
                        .accessibilityLabel(L("第 \(question.page + 1) 页，共 \(question.pages) 页", "Page \(question.page + 1) of \(question.pages)"))
                    page(1)
                }
            }
            if !question.options.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { options(compact: true) }.fixedSize()
                    VStack(alignment: .leading, spacing: 3) { options(compact: false) }
                }
                .id(question.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func options(compact: Bool) -> some View {
        ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
            Choice(number: i + 1, label: option, compact: compact) {
                engine.answerOption(i + 1, questionID: question.id)
            }
        }
    }

    private func page(_ delta: Int) -> some View {
        let title = delta < 0 ? L("上一页", "Previous page") : L("下一页", "Next page")
        return Button { engine.changeQuestionPage(delta, questionID: question.id) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(RoundButton(size: 26))
        .accessibilityLabel(title).help(title)
        .disabled(!(0..<question.pages).contains(question.page + delta))
    }
}

private struct Choice: View {
    let number: Int
    let label: String
    let compact: Bool
    let action: () -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 6 : 9) {
                Text(String(number)).font(.fyCaption.weight(.semibold)).foregroundStyle(Ink.accent)
                    .frame(minWidth: 14)
                Text(verbatim: label).font(.fyBody).fixedSize(horizontal: false, vertical: true)
                if !compact { Spacer(minLength: 0) }
            }
            .padding(.leading, 8).padding(.trailing, 11).padding(.vertical, 5)
            .frame(minHeight: 32)
            .background(hover ? Ink.tint : Ink.wash, in: .rect(cornerRadius: 10))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.quiet, lineWidth: 1)
                }
            }
            .contentShape(.rect)
        }.buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(still ? nil : .swift, value: hover)
        .accessibilityLabel(Text(verbatim: "\(number). \(label)"))
    }
}
