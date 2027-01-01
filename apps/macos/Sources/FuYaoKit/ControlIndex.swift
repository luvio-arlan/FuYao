import AppKit

/// One local observation. Resolving a name, drawing a badge and executing a click
/// refer to the same control. No editable value is ever used as a label.
struct ControlIndex: Sendable {
    struct Entry: Equatable, Sendable {
        let raw: Int
        let label: String
        let role: String
        let rect: CGRect
        let editable: Bool
        let actionable: Bool
        let focused: Bool
    }

    let shot: Scan.Shot
    let items: [Entry]

    init(_ shot: Scan.Shot) {
        self.shot = shot
        var descendants: [Int: [String]] = [:]
        // Row and button text often belongs to a nested static text or table cell.
        for (index, r) in shot.elements.enumerated() where r.shown && !r.secret && !r.edit && ["AXStaticText", "AXCell", "AXImage"].contains(r.role) {
            let name = r.label.isEmpty ? r.value : r.label
            guard !name.isEmpty, name.count <= 96 else { continue }
            var p = r.parent
            for _ in 0..<5 {
                guard let j = p, j >= 0, j < index else { break }
                let parent = shot.elements[j]
                if parent.secret || parent.edit { break }
                if parent.press {
                    if descendants[j, default: []].count < 3 { descendants[j, default: []].append(name) }
                    break
                }
                p = parent.parent
            }
        }
        var entries: [Entry] = []
        for (i, r) in shot.elements.enumerated() where r.shown && !r.secret && r.enabled && shot.frames.indices.contains(i) {
            let frame = shot.frames[i]
            guard frame.isUsable else { continue }
            // AppKit can expose a cell's label as an unlabeled AXTextField.
            // A number on the cell and another on the row would be ambiguous.
            if r.edit, r.label.isEmpty, let p = r.parent, shot.elements.indices.contains(p),
               ["AXRow","AXCell","AXOutlineRow"].contains(shot.elements[p].role) { continue }
            let interactive = r.press || r.edit
            guard interactive || r.role == "AXStaticText" else { continue }
            var name = r.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty && !r.edit {
                if ["AXStaticText", "AXLink", "AXButton", "AXCell"].contains(r.role) {
                    name = r.value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                // A button with two text runs may say "Save" and "and send".
                // An isolated run must never authorize the combined action.
                if name.isEmpty, let labels = descendants[i] {
                    name = labels.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if r.edit && AX.sensitiveName(name) { continue }
            entries.append(Entry(raw: i, label: name, role: r.role, rect: frame,
                                 editable: r.edit, actionable: interactive, focused: r.focused))
        }
        // A strict total order matters. Pairwise fuzzy y comparisons are not transitive.
        items = entries.sorted {
            let a = ($0.rect.minY / 8).rounded(), b = ($1.rect.minY / 8).rounded()
            if a != b { return a < b }
            if $0.rect.minX != $1.rect.minX { return $0.rect.minX < $1.rect.minX }
            return $0.raw < $1.raw
        }
    }

    /// A user can act on a complete spoken title or an unambiguous
    /// localized equivalent. Never activate a substring or hidden identifier.
    func matches(_ query: String, fields: Bool = false, point: Bool = false) -> [Entry] {
        matches([query], fields: fields, point: point).first ?? []
    }

    func matches(_ query: String, within: String, point: Bool) -> [Entry] {
        let options = items.filter { !$0.label.isEmpty && ($0.actionable || point) }
        let groups = options.map { shot.recordNames($0.raw) }
        let indices = Skills.matchRow(query, within: within, labels: options.map(\.label), groups: groups)
        guard indices.allSatisfy(options.indices.contains) else { return [] }
        let found = indices.map { options[$0] }
        let active = found.filter(\.actionable)
        return active.isEmpty ? found : active
    }

    func matches(_ queries: [String], fields: Bool, point: Bool = false) -> [[Entry]] {
        let options = items.filter { !$0.label.isEmpty && (fields ? $0.editable : ($0.actionable || point)) }
        let indices = Skills.matchControls(queries, labels: options.map(\.label), fields: fields)
        guard indices.count == queries.count else { return Array(repeating: [], count: queries.count) }
        return zip(queries, indices).map { query, group in
            guard group.allSatisfy(options.indices.contains) else { return [] }
            // A read-only pointer may also refer to a translated field name.
            // Keep this fallback scoped to edit boxes and never widen clicks.
            if group.isEmpty, point, !fields { return matches(query, fields: true) }
            let found = group.map { options[$0] }
            let active = found.filter(\.actionable)
            return active.isEmpty ? found : active
        }
    }
}

/// All coordinates are AX display points, measured from the upper-left of the primary display.
public struct ControlMarker: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let rect: CGRect
    public let field: Bool
    public let visual: Bool
    let session: UUID?
    public init(id: Int, title: String, rect: CGRect, field: Bool, visual: Bool, session: UUID? = nil) {
        self.session = session
        (self.id, self.title, self.rect, self.field, self.visual) = (id, title, rect, field, visual)
    }
}
