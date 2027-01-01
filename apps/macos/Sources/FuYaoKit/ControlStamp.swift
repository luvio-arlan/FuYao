import AppKit

/// Ephemeral observation fingerprints. These are never encoded in Raw,
/// exposed to the agent, logged or compared across process launches.
struct ControlStamp: Sendable {
    private static let fields = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXIdentifierAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute
    ]

    /// Same order for live overlays, action bindings and final revalidation.
    /// One call to the target app. Never ask for an editable value here.
    static func describe(_ element: AXUIElement) -> [String] {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, fields as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == fields.count,
              let base = values.first as? String, !base.isEmpty else { return [] }
        return values.map { $0 as? String ?? "" }
    }

    static func role(of identity: [String]) -> String? {
        guard identity.count == fields.count, !identity[0].isEmpty else { return nil }
        return Scan.role(identity[0], subrole: identity[1])
    }

    let identity: Int
    private let value: Int?

    init?(observed attributes: [AnyObject], editable: Bool) {
        // Same order as Binding.describe. The input is the existing AX read
        // in Scan. This adds no extra inter-process requests while scanning.
        guard attributes.count >= 12 else { return nil }
        var hash = Hasher()
        for k in [0, 1, 2, 3, 6, 11, 5] { hash.combine(attributes[k] as? String ?? "") }
        identity = hash.finalize()
        value = editable ? (attributes[4] as? String)?.hashValue : nil
    }

    func agrees(with fields: [String], initial: String?, typing: Bool) -> Bool {
        guard fields.count == 7 else { return false }
        var hash = Hasher()
        for field in fields { hash.combine(field) }
        guard hash.finalize() == identity else { return false }
        return !typing || (value != nil && initial?.hashValue == value)
    }
}
