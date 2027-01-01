import Foundation

/// 写在屏幕上的字该多大。话短就大，话长就缩到一眼能扫完；再长就不适合写在屏幕上。
public enum Lettering {
    /// 一个汉字算 1，字母数字算半个。
    public static func wide(_ s: String) -> Double { s.reduce(0) { $0 + ($1.isASCII ? 0.52 : 1) } }

    public static func size(_ text: String, settled: Bool, widest: Double = 1000) -> Double {
        // 还没写完时先按中等长度留出余地，免得一边写一边缩。
        let n = settled ? wide(text) : max(wide(text), 18)
        let rows = Double(text.split(separator: "\n").count)
        let goal: Double = switch n {
        case ..<7: 84
        case ..<15: 66
        case ..<31: 52
        case ..<70: 42
        case ..<130: 34
        default: 28
        }
        let fit = rows > 3 ? min(goal, 36) : goal
        // 短句尽量一行放下。
        return n < 15 && rows <= 1 ? max(34, min(fit, widest / max(1, n) * 0.96)) : fit
    }

    /// 一行该排多宽。分成几行时每行差不多长，不会最后孤零零剩两个字。
    public static func column(_ text: String, size: Double, widest: Double) -> Double {
        guard !text.contains("\n") else { return widest }
        let long = wide(text) * size, rows = (long / widest).rounded(.up)
        return rows < 2 || rows > 4 ? widest : min(widest, long / rows + size * 1.6)
    }

    /// 要分两行时，在靠近正中的标点后面断开，不把一个词拆成两半。
    public static func broken(_ text: String, size: Double, widest: Double) -> String {
        let all = wide(text)
        guard !text.contains("\n"), all * size > widest, all * size <= widest * 2 else { return text }
        var n = 0.0, best: (at: String.Index, off: Double)?
        for i in text.indices {
            n += text[i].isASCII ? 0.52 : 1
            let end = text.index(after: i), off = abs(n / all - 0.5)
            guard "，。；：、！？,;:!?".contains(text[i]), end < text.endIndex, off < 0.2, max(n, all - n) * size <= widest, off < best?.off ?? 1 else { continue }
            best = (end, off)
        }
        guard let at = best?.at else { return text }
        return text[..<at] + "\n" + text[at...].drop { $0 == " " }
    }

    public static func fits(_ text: String) -> Bool {
        let t = plain(text), lines = t.split(separator: "\n")
        guard wide(t) <= 240, lines.count <= 9 else { return false }
        return !["```", "](", "|--", "| -", "http://", "https://"].contains(where: text.contains) && !lines.contains { $0.hasPrefix("|") }
    }

    /// 去掉只有排版时才有用的记号，列表换成圆点。
    public static func plain(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: true).map { line in
            var l = line.trimmingCharacters(in: .whitespaces)
            while l.hasPrefix("#") { l.removeFirst() }
            l = l.trimmingCharacters(in: .whitespaces)
            for mark in ["- ", "* ", "• "] where l.hasPrefix(mark) { l = "· " + l.dropFirst(mark.count) }
            return l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        }.joined(separator: "\n")
    }

    /// 说了很长一段时，只留最近的几句在眼前。
    public static func tail(_ text: String, limit: Double = 72) -> String {
        guard wide(text) > limit else { return text }
        var out: [Character] = [], n = 0.0
        for c in text.reversed() {
            n += c.isASCII ? 0.52 : 1
            if n > limit { break }
            out.append(c)
        }
        return "…" + String(out.reversed())
    }
}
