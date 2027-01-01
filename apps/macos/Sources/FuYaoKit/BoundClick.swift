import AppKit

/// Only the host can choose the evidence source. Never read an editable
/// value or a password to check focus. No model-supplied label or role.
@MainActor
struct BoundClick {
    private let element: AXUIElement
    private let role: String
    private let effect: ClickEffect
    private let save: BoundForm?

    init(_ binding: Actuator.Binding, element: AXUIElement, role: String, adapter: FormAdapter?) {
        self.element = element
        self.role = role
        if role == "AXButton", let adapter, adapter.app == binding.window.app,
           adapter.key(element) == "save" {
            save = try? BoundForm(binding.window,adapter)
            effect = .unobservable
        } else {
            save = nil
            effect = ClickEffect(role:role,before:Self.read(element,role))
        }
    }

    var unobservable: Bool { save == nil && effect == .unobservable }

    func matches(_ binding: Actuator.Binding) -> Bool {
        guard let live = binding.element, CFEqual(live,element), binding.sameControl(),
              ControlStamp.role(of:binding.identity) == role, !AX.protected(live) else { return false }
        if let save {
            return save.adapter.key(live) == "save" && ClickEffect.savedOnce(save.initial,save.read())
        }
        return effect.matches(Self.read(live,role))
    }

    private static func read(_ element: AXUIElement, _ role: String) -> ClickEffect.State {
        switch role {
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField":
            return .init(focused:AX.attr(element,kAXFocusedAttribute))
        case "AXRadioButton", "AXTab":
            return .init(selected:AX.attr(element,kAXSelectedAttribute),value:AX.attr(element,kAXValueAttribute))
        case "AXCheckBox", "AXSwitch", "AXToggle":
            return .init(value:AX.attr(element,kAXValueAttribute))
        default:
            return .init(expanded:AX.attr(element,kAXExpandedAttribute))
        }
    }
}
