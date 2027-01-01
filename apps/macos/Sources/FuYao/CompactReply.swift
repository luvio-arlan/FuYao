import AppKit
import FuYaoKit
import SwiftUI

/// Plain replies use a single translucent line, or two at narrow widths.
/// Rich content and lists stay in the scrollable reply view.
struct CompactReply: View {
    let engine: TaskEngine
    let text: String
    let limit: CGFloat
    let complete: Bool
    private let width: CGFloat
    private var stop: (() -> Void)?

    init?(_ raw: String, engine: TaskEngine, limit: CGFloat, complete: Bool) {
        guard raw.utf8.count <= 320 else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.contains(where: \.isNewline),
              !["#", "- ", "• ", "> "].contains(where: line.hasPrefix),
              !["**", "__", "~~", "](", "\u{0060}"].contains(where: line.contains) else { return nil }
        let width = (line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width
        guard width <= min(580, (limit - 100) * 1.85) else { return nil }
        self.engine = engine
        self.text = line
        self.limit = min(Layout.barWidth, limit)
        self.complete = complete
        self.width = ceil(width) + 2
    }

    func withStop(_ action: @escaping () -> Void) -> Self {
        var result = self
        result.stop = action
        return result
    }

    var body: some View {
        // 15 + 5 margins, 28 copy, optional 27 stop and 5pt gaps.
        let maxText = max(60, limit - (stop == nil ? 53 : 85))
        let fit = complete && width < maxText - 18 ? width : maxText
        HStack(spacing: 5) {
            Text(verbatim: text)
                .font(.system(size: 14))
                .lineSpacing(2)
                .textSelection(.enabled)
                .frame(width: fit, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 3)
            CopyAnswer(engine: engine)
                .opacity(complete ? 1 : 0)
                .disabled(!complete)
                .accessibilityHidden(!complete)
            if let stop { Halt(size: 27, tap: stop) }
        }
        .padding(.leading, 15)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .glass(19, milk: 0.9, lift: 0.59)
    }
}

struct CopyAnswer: View {
    let engine: TaskEngine
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var still
    private var title: String { copied ? L("已复制", "Copied") : L("复制回答", "Copy answer") }

    var body: some View {
        Button {
            engine.copyAnswer()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(copied ? Ink.success : Ink.quiet)
                .contentTransition(still ? .identity : .opacity)
        }
        .buttonStyle(RoundButton(size: 28))
        .accessibilityLabel(title)
        .help(title)
        .animation(still ? nil : .swift, value: copied)
        .onChange(of: engine.answer?.text) { copied = false }
        .task(id: engine.copyAcknowledgement) {
            guard let start = engine.copyAcknowledgement else { copied = false; return }
            let end = start.advanced(by: .milliseconds(1400))
            guard end > .now else { copied = false; return }
            copied = true
            try? await Task.sleep(until: end, clock: .continuous)
            if !Task.isCancelled { copied = false }
        }
    }
}
