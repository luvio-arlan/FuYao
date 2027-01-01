import Foundation

/// 把接口里的模型代号变成人看的名字：`gpt-6.1-terra` → GPT 6.1 Terra，`qwen3:4b` → Qwen 3 4B。
/// 按规则拆，不逐个登记，新模型出来也认得。代号本身不改，只管显示。
public enum ModelName {
    /// 写法特别的牌子，首字母大写概括不了。
    private static let brands: [String: String] = [
        "deepseek": "DeepSeek", "chatgpt": "ChatGPT", "openai": "OpenAI", "minimax": "MiniMax", "internlm": "InternLM", "internvl": "InternVL",
        "chatglm": "ChatGLM", "codellama": "Code Llama", "starcoder": "StarCoder", "smollm": "SmolLM", "qwq": "QwQ", "qvq": "QVQ", "mimo": "MiMo",
        "longcat": "LongCat", "lfm": "LFM", "xai": "xAI", "openrouter": "OpenRouter", "bytedance": "ByteDance", "nvidia": "NVIDIA",
    ]
    private static let capitals: Set<String> = [
        "gpt", "glm", "vl", "ai", "oss", "api", "moe", "gguf", "mlx", "llm", "tts", "asr", "hd", "xl", "it", "ernie", "rl", "sft", "dpo", "fp", "bf", "awq", "gptq", "abab",
    ]

    public static func pretty(_ raw: String) -> String { parts(raw).name }

    /// 同一张清单里去掉日期后重了名的，把日期补回来，免得选错。
    public static func list(_ raw: [String]) -> [String] {
        let all = raw.map(parts)
        let count = Dictionary(all.map { ($0.name, 1) }, uniquingKeysWith: +)
        let named = all.map { p in count[p.name, default: 1] > 1 && !p.date.isEmpty ? AppLanguage.usesEnglish ? "\(p.name) (\(p.date))" : "\(p.name)（\(p.date)）" : p.name }
        // 还重名就亮出原始代号，宁可难看也不能分不清。
        let again = Dictionary(named.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(named, raw).map { again[$0, default: 1] > 1 ? "\($0)（\($1)）" : $0 }
    }

    private static func parts(_ raw: String) -> (name: String, date: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // `厂商/模型` 只留模型；网址或路径里带空格的名字不动。
        if !s.contains(" "), let last = s.split(separator: "/").last { s = String(last) }
        guard !s.isEmpty else { return (raw, "") }
        for tail in [":latest", "-latest"] where s.lowercased().hasSuffix(tail) { s.removeLast(tail.count) }
        for tail in [".gguf", "-gguf"] where s.lowercased().hasSuffix(tail) { s.removeLast(tail.count) }
        // 量化写法是一个整体，里面的下划线不能拆。
        s = s.replacing(#/(?i)[-_:. ](i?q\d(?:_[a-z0-9]+)*)$/#) { " " + $0.1.uppercased() }
        var date = ""
        if let m = s.firstMatch(of: #/[-@](20\d\d)-?(0[1-9]|1[0-2])-?(0[1-9]|[12]\d|3[01])(?=$|[-: ])/#) {
            date = "\(m.1)-\(m.2)-\(m.3)"
            s.removeSubrange(m.range)
        }
        var words: [String] = []
        let quant = s.split(separator: " ").last.map(String.init).flatMap { $0.wholeMatch(of: #/I?Q\d(?:_[A-Z0-9]+)+/#) != nil ? $0 : nil }
        if let quant { s.removeLast(quant.count) }
        for piece in s.split(whereSeparator: { "-_: @".contains($0) }).map(String.init) {
            // 5-6 是 5.6：一位数挨着一两位数，就是版本号。
            if let last = words.last, last.wholeMatch(of: #/\d/#) != nil, piece.wholeMatch(of: #/\d{1,2}/#) != nil, !piece.hasPrefix("0") || piece == "0" {
                words[words.count - 1] = last + "." + piece
            } else { words += word(piece, first: words.isEmpty) }
        }
        if let quant { words.append(quant) }
        let name = words.joined(separator: " ")
        return (name.isEmpty ? raw : name, date)
    }

    private static func word(_ w: String, first: Bool) -> [String] {
        let low = w.lowercased()
        if let b = brands[low] { return [b] }
        if capitals.contains(low) { return [low.uppercased()] }
        // 4b、8x7b、e4b、235b：参数量。128k：上下文。
        if low.wholeMatch(of: #/[a-z]?\d+(\.\d+)?[bmkt]/#) != nil, !(first && low.first?.isLetter == true) { return [low.uppercased()] }
        if let m = low.wholeMatch(of: #/(\d+)x(\d+(?:\.\d+)?)b/#) { return ["\(m.1)x\(m.2)B"] }
        if let m = low.wholeMatch(of: #/(\d+)bit/#) { return ["\(m.1)-bit"] }
        // qwen3.5、llama3.1、gpt4o：牌子和版本粘在一起的拆开。
        if let m = low.wholeMatch(of: #/([a-z]{3,})(\d.*)/#) {
            let head = String(w.prefix(m.1.count)), tail = String(m.2)
            return word(head, first: first) + word(tail, first: false)
        }
        // o3、o4 是 OpenAI 自己的小写写法；4o 同理。
        if low.wholeMatch(of: #/o\d+/#) != nil || low.wholeMatch(of: #/\d+(\.\d+)?o/#) != nil { return [low] }
        // r1、v3、k2.5、m2：代号大写。
        if low.wholeMatch(of: #/[a-z]\d+(\.\d+)*/#) != nil { return [low.uppercased()] }
        // 已经有大小写讲究的，照原样。
        if w != low { return [w] }
        return [w.prefix(1).uppercased() + w.dropFirst()]
    }
}

public extension ModelStore.Choice {
    /// 服务商给了名字也统一成同一种写法。
    static func titles(_ list: [ModelStore.Choice]) -> [String] { ModelName.list(list.map { $0.name }) }
}
