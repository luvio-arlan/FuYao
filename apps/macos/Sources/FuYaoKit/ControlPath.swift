import AppKit

/// A row renderer can reuse a button without changing its label, frame,
/// identifier or AX handle. Bind those to the surrounding record too. Never
/// derive an anchor from a password, editable value or offscreen row.
extension Scan.Shot {
    /// Populate while walking already-read nodes. Text labels under a row or
    /// an otherwise nameless button can be the only clue to its identity.
    mutating func indexCaption(_ raw: Int) {
        let child = elements[raw]
        guard child.shown, !child.secret, !child.edit,
              ["AXStaticText","AXHeading"].contains(child.role),
              !child.value.isEmpty || !child.label.isEmpty else { return }
        var p = child.parent
        for _ in 0..<8 {
            guard let i = p, i >= 0, i < raw else { return }
            let node = elements[i]
            guard !node.secret, !node.edit else { return }
            if node.role == "AXRow" || node.role == "AXOutlineRow" || (node.press && node.label.isEmpty) {
                if captions[i, default: []].count < 2 { captions[i, default: []].append(raw) }
                if node.role == "AXRow" || node.role == "AXOutlineRow" { return }
            }
            p = node.parent
        }
    }

    func rootOfControl(_ raw: Int) -> [Int] {
        guard elements.indices.contains(raw), !elements[raw].secret else { return [] }
        var indices = captions[raw] ?? []
        var p = elements[raw].parent
        var hasGroup = false
        for _ in 0..<12 {
            guard let i = p, i >= 0, i < raw else { break }
            let node = elements[i]
            guard !node.secret, !node.edit else { break }
            if node.role == "AXRow" || node.role == "AXOutlineRow" {
                indices.append(i)
                indices += captions[i] ?? []
                break
            }
            if !hasGroup, !node.label.isEmpty, ["AXGroup","AXTable","AXList","AXSheet","AXDialog"].contains(node.role) {
                indices.append(i)
                hasGroup = true
            }
            p = node.parent
        }
        return indices
    }

    /// Only names that will be revalidated by ControlPath are eligible.
    /// An unnamed button's own caption is not the name of its record.
    func recordNames(_ raw: Int) -> [String] {
        let own = captions[raw] ?? []
        return rootOfControl(raw).compactMap { i in
            guard !own.contains(i), elements.indices.contains(i) else { return nil }
            let node = elements[i]
            guard node.shown, !node.secret, !node.edit else { return nil }
            let caption = node.role == "AXStaticText" || node.role == "AXHeading"
            let name = node.label.isEmpty && caption ? node.value : node.label
            guard !name.isEmpty, name.utf8.count <= 384 else { return nil }
            return name
        }
    }

    /// A numbered choice is valid only in the same local context. The
    /// fingerprint is session-local, not a portable ID or a persisted hash.
    func guideIdentity(_ raw: Int) -> Int? {
        guard elements.indices.contains(raw), !elements[raw].secret else { return nil }
        var h = Hasher()
        for i in [raw] + rootOfControl(raw) {
            guard elements.indices.contains(i) else { return nil }
            let r = elements[i]
            guard !r.secret else { return nil }
            h.combine(r.role)
            h.combine(r.ident)
            h.combine(r.label)
            h.combine(stamps[i]?.identity)
            h.combine(indexedRows[i])
            if !r.edit && ["AXStaticText","AXHeading"].contains(r.role) { h.combine(r.value) }
        }
        return h.finalize()
    }
}

/// Retained only for one selected control. Each witness reuses data from
/// the scan. Only the few names needed at dispatch require a live AX read.
@MainActor
struct ControlPath {
    private struct Witness {
        let ref: AXUIElement
        let stamp: ControlStamp
        let caption: Int?
    }
    private let surrounding: [Witness]
    private let target: AXUIElement
    private let clips: [AXUIElement]
    private let row: (ref: AXUIElement, table: AXUIElement, index: Int)?
    private let linked: (ref: AXUIElement, nameHash: Int)?

    init?(shot: Scan.Shot, raw: Int) {
        guard shot.refs.indices.contains(raw), shot.elements.indices.contains(raw) else { return nil }
        target = shot.refs[raw]
        var viewports = [AXUIElement]()
        var at = raw
        while let i = shot.elements[at].parent {
            guard i >= 0, i < at, shot.refs.indices.contains(i) else { return nil }
            if shot.elements[i].role == "AXScrollArea", shot.frames.indices.contains(i), !shot.frames[i].isNull {
                viewports.append(shot.refs[i])
            }
            at = i
        }
        clips = viewports
        let chain = shot.rootOfControl(raw)
        var witnesses = [Witness]()
        for i in chain {
            guard shot.refs.indices.contains(i), let stamp = shot.stamps[i],
                  !shot.elements[i].secret, !shot.elements[i].edit else { return nil }
            let node = shot.elements[i]
            let caption = ["AXStaticText","AXHeading"].contains(node.role) && !node.value.isEmpty
                ? node.value.hashValue : nil
            witnesses.append(Witness(ref: shot.refs[i], stamp: stamp, caption: caption))
        }
        surrounding = witnesses
        if let i = ([raw] + chain).first(where: { shot.indexedRows[$0] != nil }),
           let index = shot.indexedRows[i] {
            guard let table = shot.elements[i].parent, shot.refs.indices.contains(table),
                  shot.elements[table].role == "AXTable" else { return nil }
            row = (shot.refs[i], shot.refs[table], index)
        } else {
            row = nil
        }
        if let hash = shot.linkedLabels[raw] { linked = (shot.refs[raw], hash) }
        else { linked = nil }
    }

    func visibleFrame(in bounds: CGRect = .infinite) -> CGRect? {
        guard let frame = AX.frame(target), Scan.visible(frame, inside: bounds) else { return nil }
        var visible = frame.intersection(bounds)
        for area in clips {
            guard let clip = AX.frame(area), Scan.visible(visible, inside: clip) else { return nil }
            visible = visible.intersection(clip)
        }
        return visible
    }

    func current() -> Bool {
        if let row {
            guard let parent = AX.element(row.ref, kAXParentAttribute), CFEqual(parent, row.table),
                  AX.attr(row.ref, kAXIndexAttribute) as Int? == row.index else { return false }
        }
        if !clips.isEmpty, visibleFrame() == nil { return false }
        if let linked {
            guard let label = AX.element(linked.ref, kAXTitleUIElementAttribute),
                  let text: String = AX.attr(label, kAXValueAttribute), text.hashValue == linked.nameHash else { return false }
        }
        for w in surrounding {
            let identity = ControlStamp.describe(w.ref)
            guard w.stamp.agrees(with: identity, initial: nil, typing: false) else { return false }
            if let digest = w.caption {
                guard let text: String = AX.attr(w.ref, kAXValueAttribute),
                      String(text.prefix(2000)).trimmingCharacters(in: .whitespacesAndNewlines).hashValue == digest else { return false }
            }
        }
        return true
    }
}
