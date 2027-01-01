import CoreGraphics

/// AX coordinates use a top-left origin in global screen space. Describe a
/// control relative to its own window, including on a secondary display.
enum GuideLocation: Int, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    init?(control: CGRect, window: CGRect) {
        guard window.isUsable, control.isUsable else { return nil }
        let part = window.intersection(control)
        guard part.isUsable else { return nil }
        func band(_ f: CGFloat) -> Int { f < 1.0/3 ? 0 : f > 2.0/3 ? 2 : 1 }
        let column = band((part.midX - window.minX) / window.width)
        let row = band((part.midY - window.minY) / window.height)
        self.init(rawValue: row * 3 + column)
    }

    var words: String {
        switch self {
        case .topLeft: L("左上方", "at the top left")
        case .top: L("上方", "at the top")
        case .topRight: L("右上方", "at the top right")
        case .left: L("左侧", "on the left")
        case .center: L("中央", "in the center")
        case .right: L("右侧", "on the right")
        case .bottomLeft: L("左下方", "at the bottom left")
        case .bottom: L("下方", "at the bottom")
        case .bottomRight: L("右下方", "at the bottom right")
        }
    }

    func describe(_ title: String) -> String {
        let name = String(title.prefix(36))
        return name.isEmpty
            ? L("在窗口\(words)。", "It’s \(words) of the window.")
            : L("「\(name)」在窗口\(words)。", "\(name) is \(words) of the window.")
    }
}
