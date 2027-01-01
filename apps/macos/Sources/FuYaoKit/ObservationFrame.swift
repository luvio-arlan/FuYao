import Foundation

/// High-frequency in-process equivalent of the JSON observe call. One bounded
/// byte array, no object graph or live AX reference crosses this boundary.
/// The wire contract and cross-language fixtures live in Core/crates/ffi.
struct ObservationFrame: Sendable {
    enum Invalid: Error { case size, parent }
    static let visual = "AXVisualText"
    private static let maximum = 32 * 1024 * 1024
    private(set) var bytes = [UInt8]()

    /// `words` 是从画面上认出来的字，排在控件后面；没有可核对的控件，单独标成一种角色。
    init(_ shot: Scan.Shot, words: [WindowWords.Word] = []) throws {
        let words = shot.elements.isEmpty ? [] : words.prefix(160)
        guard shot.elements.count + words.count <= 65_536 else { throw Invalid.size }
        bytes.reserveCapacity(128 + shot.elements.count * 58)
        bytes.append(contentsOf: "FYO1".utf8)
        word(shot.elements.count + words.count)
        bytes.append(shot.partial ? 1 : 0)
        try string(shot.app)
        try string(shot.window)
        try string(shot.windowKey)
        // 位置按窗口的千分之几算，和附给模型的画面是同一套。
        let window = shot.frames.count == shot.elements.count ? shot.frames.first.flatMap { $0.isUsable ? $0 : nil } : nil
        for (i,node) in shot.elements.enumerated() {
            if i % 256 == 0 { try Task.checkCancellation() }
            if let p = node.parent {
                guard p >= 0, p < i else { throw Invalid.parent }
                word(p+1)
            } else { word(0) }
            var flags: UInt8 = 0
            if node.enabled { flags |= 1 }
            if node.press { flags |= 2 }
            if node.edit { flags |= 4 }
            if node.focused { flags |= 8 }
            if node.secret { flags |= 16 }
            if node.shown { flags |= 32 }
            let place = node.shown && (node.press || node.edit) ? window.flatMap { Self.place(shot.frames[i], in: $0) } : nil
            if place != nil { flags |= 64 }
            bytes.append(flags)
            try string(node.role)
            if node.shown && !node.secret {
                try string(node.label)
                try string(node.value)
                try string(node.ident)
            }
            if let place { add(place) }
        }
        for w in words {
            word(1)
            let place = window.flatMap { Self.place(w.rect, in: $0) }
            bytes.append(1 | 2 | 32 | (place == nil ? 0 : 64))
            try string(Self.visual)
            try string(w.text)
            try string("")
            try string("")
            if let place { add(place) }
        }
    }

    static func place(_ r: CGRect, in window: CGRect) -> [UInt16]? {
        let v = r.intersection(window)
        guard r.isUsable, !v.isNull, v.width > 0, v.height > 0 else { return nil }
        func unit(_ n: CGFloat, _ whole: CGFloat) -> UInt16 { UInt16(min(1000, max(0, (n / whole * 1000).rounded()))) }
        return [unit(v.minX - window.minX, window.width), unit(v.minY - window.minY, window.height), unit(v.width, window.width), unit(v.height, window.height)]
    }

    private mutating func add(_ place: [UInt16]) {
        for n in place { bytes.append(UInt8(truncatingIfNeeded: n)); bytes.append(UInt8(truncatingIfNeeded: n >> 8)) }
    }

    private mutating func word(_ value: Int) {
        let n = UInt32(value)
        bytes.append(UInt8(truncatingIfNeeded: n))
        bytes.append(UInt8(truncatingIfNeeded: n >> 8))
        bytes.append(UInt8(truncatingIfNeeded: n >> 16))
        bytes.append(UInt8(truncatingIfNeeded: n >> 24))
    }

    private mutating func string(_ text: String) throws {
        let length = text.utf8.count
        guard length <= 1_048_576, bytes.count + 4 + length <= Self.maximum else { throw Invalid.size }
        word(length)
        if length > 0 { bytes.append(contentsOf: text.utf8) }
    }
}

struct PreparedScene: Sendable {
    let frame: ObservationFrame
    let names: [String]
    let baseline: Scan.Print

    /// Collect the model input, dictation hints and readback baseline from
    /// the exact same scan. Keep the single mutable agent on its owner actor.
    @concurrent static func prepare(_ shot: Scan.Shot, words: [WindowWords.Word] = []) async throws -> Self {
        try Task.checkCancellation()
        let frame = try ObservationFrame(shot, words: words)
        let result = Self(frame: frame, names: TaskEngine.names(in: shot) + words.prefix(40).map(\.text).filter { (2...24).contains($0.count) }, baseline: Scan.print(of: shot))
        try Task.checkCancellation()
        return result
    }
}
