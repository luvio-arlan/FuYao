import Foundation

/// 有没有人在说话，只和这间屋子此刻的底噪比，不看绝对音量。
/// 系统里的输入音量常被调得很低；固定门限会把听清的话整句丢掉。
struct Loudness {
    private(set) var floor: Float = 0.004
    private var heardAny = false
    private var peak: Float = 0
    private var ceiling: Float = 0.02
    private(set) var everRose = false

    /// 比纯底噪明显高出一截，但还不足以单独断定是人声。
    var rose: Bool { peak > max(0.0004, floor * 2) }

    mutating func hears(_ raw: Float, for seconds: Double) -> Bool {
        // 第一段声音就是这间屋子的起点，吵的地方不必先误判一次。
        if !heardAny { (floor, heardAny) = (min(0.02, max(floor, raw)), true) }
        floor = raw < floor ? max(0.0001, raw) : min(0.02, floor * Float(pow(1.1, seconds)))
        peak = max(peak, raw)
        ceiling = max(0.003, raw, ceiling * Float(pow(0.8, seconds)))
        let active = raw > max(0.0012, floor * 3)
        if active || rose { everRose = true }
        return active
    }

    mutating func settle() { peak = 0 }

    /// 小声说话时，花瓣也要跟着动。
    func meter(_ raw: Float) -> Float {
        let quiet = floor * 1.6
        return raw <= quiet ? 0 : min(1, (raw - quiet) / max(0.003, ceiling * 0.85))
    }
}
