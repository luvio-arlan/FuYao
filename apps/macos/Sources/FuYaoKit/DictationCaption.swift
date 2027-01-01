import AppKit
import CoreText

/// A visual excerpt only. A partial token at the left edge can change the
/// meaning of a command ("invoices" becomes "voices"). Prefer a complete
/// trailing phrase. Keep the original string for speech, actions and AX.
@MainActor
public enum DictationCaption {
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let ellipsis = ceil(("…" as NSString).size(withAttributes: [.font: font]).width)

    public static func visible(_ raw: String, width: CGFloat) -> String {
        guard width.isFinite, width > ellipsis + 2 else { return raw }
        // A long utterance may be revised dozens of times. Only shape the
        // end that could fit, and leave a continuous CJK run to native clipping.
        let start = raw.index(raw.endIndex, offsetBy: -96, limitedBy: raw.startIndex) ?? raw.startIndex
        let tail = start == raw.startIndex ? raw : "…" + raw[start...]
        guard tail.contains(where: \.isWhitespace) else { return tail }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: tail, attributes: [.font: font]))
        let available = width - 2
        let size = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        guard size > available else { return tail }

        let last = CTLineGetOffsetForStringIndex(line, tail.utf16.count, nil)
        var afterSpace = false
        for i in tail.indices {
            let space = tail[i].isWhitespace
            if afterSpace && !space {
                let position = CTLineGetOffsetForStringIndex(line, i.utf16Offset(in: tail), nil)
                if abs(last - position) + ellipsis <= available {
                    return "…" + tail[i...]
                }
            }
            afterSpace = space
        }
        // A single very long word, code, or URL still shows its suffix.
        return tail
    }
}
