import Foundation

/// Only explicit numbered choices carry this local evidence. A second
/// capture may have a different timestamp but must have the same context.
struct VisualLayout: Sendable, Equatable {
    let tiles: VisualTiles
    let instance, focusEpoch: UInt64
    let windowId: String
    let maskRev: UInt32
    let masks: [CGRect]
}

/// A recognized text box in top-left screen points. Synthetic discovery
/// probes have no recognition confidence and can never witness a tap.
struct VisualWord: Sendable, Equatable {
    let text: String
    let rect: CGRect
    let id: UInt32
    var confidence: Float = 0
    var layout: VisualLayout?

    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    static func singleTap(_ params: [String: String]) -> Bool {
        (params["button"] ?? "left") == "left" && (params["times"] ?? "1") == "1"
            && ["hold", "onto", "onto_name", "to_x", "to_y"].allSatisfy { params[$0] == nil }
    }

    func authorized(label: String?, params: [String: String]) -> Bool {
        id != 0 && layout != nil && params["origin"] == "user"
            && params["grounding"] == "visual" && Self.singleTap(params)
            && label?.utf8.elementsEqual(text.utf8) == true
    }

    /// A native button, an actionable wrapper, or an unexplained layer
    /// needs its own AX binding. Do not tap through it with an OCR permit.
    static func passive(_ role: String, subrole: String, actions: [String]) -> Bool {
        ["AXGroup", "AXStaticText", "AXImage", "AXWebArea", "AXScrollArea", "AXLayoutArea",
         "AXLayoutItem", "AXSplitGroup", "AXUnknown"].contains(role)
            && ["", "AXUnknown"].contains(subrole)
            && actions.allSatisfy { $0 == "AXScrollToVisible" || $0 == "AXShowMenu" }
    }

    /// A request may say "Play button" for "Play". Never erase signs,
    /// punctuation or part of a longer control name to make it match.
    static func identifies(_ request: String, label: String) -> Bool {
        let a = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.utf8.elementsEqual(b.utf8) { return true }
        return ["按钮", "图标", "选项", "标签", "链接", "输入框", " button", " icon", " link", " tab"]
            .contains { a.utf8.elementsEqual((b + $0).utf8) }
    }

    func matches(_ other: Self) -> Bool {
        id == other.id && text.utf8.elementsEqual(other.text.utf8)
            && abs(rect.midX - other.rect.midX) <= 3 && abs(rect.midY - other.rect.midY) <= 3
            && abs(rect.width - other.rect.width) <= 5 && abs(rect.height - other.rect.height) <= 5
    }

    private func usable(in bounds: CGRect, avoiding masks: [CGRect]) -> Bool {
        id != 0 && (0.45...1).contains(confidence)
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && bounds.encloses(rect)
            && masks.allSatisfy { $0.isUsable && !$0.intersects(rect) }
    }

    /// Validate the actual point against both observations. An identical
    /// label elsewhere is fine. Another reading over this location is not.
    func present(at point: CGPoint, among words: [Self], window: UInt32,
                 bounds: CGRect, masks: [CGRect]) -> Bool {
        guard id == window, bounds.isUsable, usable(in: bounds, avoiding: masks),
              abs(point.x - center.x) <= 3, abs(point.y - center.y) <= 3 else { return false }
        let footprint = CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        guard rect.encloses(footprint) else { return false }
        var found = false
        for word in words {
            guard word.id == window, word.rect.isUsable else { return false }
            if !word.rect.intersects(footprint) { continue }
            guard !found, matches(word), layout == word.layout, word.usable(in: bounds, avoiding: masks),
                  word.rect.encloses(footprint) else { return false }
            found = true
        }
        return found
    }
}
