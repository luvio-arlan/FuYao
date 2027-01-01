import Foundation

/// Only observations of the retained target can satisfy these conditions.
/// An update to a different label, pixel or window is intentionally not an input.
enum ClickEffect: Equatable, Sendable {
    case focus, selected, expand(to: Bool), toggle(to: Int), unobservable

    struct State: Sendable {
        var focused: Bool?
        var selected: Bool?
        var expanded: Bool?
        var value: Int?
    }

    static func supported(_ role: String) -> Bool {
        switch role {
        case "AXTextField", "AXSearchField", "AXTextArea", "AXComboBox",
             "AXRadioButton", "AXTab", "AXSwitch", "AXToggle", "AXCheckBox",
             "AXDisclosureTriangle", "AXButton", "AXMenuButton", "AXPopUpButton": true
        default: false
        }
    }

    init(role: String, before: State) {
        switch role {
        case "AXTextField", "AXSearchField", "AXTextArea", "AXComboBox":
            self = .focus
        case "AXTab", "AXRadioButton":
            self = .selected
        case "AXSwitch", "AXToggle", "AXCheckBox":
            if let value = before.value, value == 0 || value == 1 { self = .toggle(to:1-value) }
            else { self = .unobservable }
        case "AXDisclosureTriangle", "AXButton", "AXMenuButton", "AXPopUpButton":
            if let expanded = before.expanded { self = .expand(to:!expanded) }
            else { self = .unobservable }
        default:
            self = .unobservable
        }
    }

    func matches(_ after: State) -> Bool {
        switch self {
        case .focus: after.focused == true
        case .selected: after.selected == true || after.value == 1
        case .expand(let expanded): after.expanded == expanded
        case .toggle(let new): after.value == new
        case .unobservable: false
        }
    }

    /// Explicit button presses need a new receipt. A request to *have*
    /// a draft may already be satisfied and uses FormTransaction instead.
    static func savedOnce(_ before: FormSnapshot, _ live: FormSnapshot?) -> Bool {
        guard before.usable, let live, before.sameForm(live), live.saves == before.saves + 1 else { return false }
        return FormSnapshot.equal(before.values,live.values) && FormSnapshot.equal(before.values,live.saved)
    }
}
