import AppKit

/// 控件树全不全，拿画面对账，不数个数。播放器常常给出几十个有名字的链接，偏偏漏了搜索框。
struct Audit {
    private let window: String, size: CGSize, count: Int, at: Double
    /// 画面上有的，控件树说不全。
    let short: Bool

    init(_ shot: Scan.Shot, short: Bool) {
        (window, size, count, at) = (shot.windowKey + shot.window, shot.frames.first?.size ?? .zero, shot.elements.count, Ledger.now)
        self.short = short
    }

    /// 刚对过、对得上，窗口也没怎么变，就不用再看画面。
    @MainActor func clears(_ s: Scan.Shot) -> Bool {
        !short && Ledger.now - at < 20_000 && window == s.windowKey + s.window && size == s.frames.first?.size
            && abs(s.elements.count - count) * 5 <= max(count, 10)
    }
}

/// 模型拿主意时看到的样子。
struct Basis {
    /// 那时给它看过画面。
    let pictured: Bool
    private let window: String, size: CGSize, names: Set<String>

    init(_ shot: Scan.Shot, _ words: [WindowWords.Word], pictured: Bool) {
        (window, size, names, self.pictured) = (shot.windowKey, shot.frames.first?.size ?? .zero, Self.names(shot, words), pictured)
    }

    private static func names(_ shot: Scan.Shot, _ words: [WindowWords.Word]) -> Set<String> {
        Set((shot.elements.dropFirst().filter { $0.shown && !$0.secret }.map { $0.label.isEmpty ? $0.value : $0.label } + words.map(\.text))
            .filter { $0.contains(where: \.isLetter) }.map { String($0.prefix(40)) })
    }

    /// 换了窗口、改了大小，或者原来的东西大半不见了。
    func turned(_ shot: Scan.Shot, _ words: [WindowWords.Word]) -> Bool {
        let now = shot.frames.first?.size ?? .zero
        if window != shot.windowKey || abs(now.width - size.width) > 2 || abs(now.height - size.height) > 2 { return true }
        guard names.count >= 6 else { return false }
        return names.intersection(Self.names(shot, words)).count * 5 < names.count * 3
    }
}

extension Scan.Shot {
    /// 画面上的这个字，控件树里说得出来。
    func explains(_ w: WindowWords.Word) -> Bool {
        guard let window = frames.first else { return false }
        let c = CGPoint(x: w.rect.midX, y: w.rect.midY), big = window.width * window.height * 0.2
        return elements.indices.dropFirst().contains { i in
            let e = elements[i]
            guard e.shown, !(e.label.isEmpty && e.value.isEmpty) else { return false }
            let f = displayFrame(i)
            guard f.isUsable, f.insetBy(dx: -4, dy: -4).contains(c) else { return false }
            return f.width * f.height < big || e.value.contains(w.text) || e.label.contains(w.text)
        }
    }
}
