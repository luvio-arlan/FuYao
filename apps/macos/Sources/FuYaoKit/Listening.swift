import AppKit
import AVFoundation
import CoreAudio

/// 叫名字。只认一句话开头的「扶摇」，别人聊天时提到不算。
enum WakeName {
    /// 返回名字后面的话。没叫返回 nil，只叫了名字返回空字符串。
    static func after(_ text: String) -> String? {
        var rest = Substring(text)
        trim(&rest)
        for hello in ["你好", "嘿", "喂", "哎", "诶", "欸", "嗨", "hello", "hey", "hi", "ok"] where rest.lowercased().hasPrefix(hello) {
            rest = rest.dropFirst(hello.count)
            trim(&rest)
            break
        }
        let lower = rest.lowercased()
        for name in ["fuyao", "fu yao", "foo yao", "fu yow"] where lower.hasPrefix(name) {
            let tail = rest.dropFirst(name.count)
            // “Fuyao’s” 之类是在说它，不是在叫它。
            if let c = tail.first, c.isLetter || c == "'" || c == "’", c.isASCII { return nil }
            return clean(tail)
        }
        let name = rest.prefix(2)
        guard name.count == 2, sound(name) == "fu yao" else { return nil }
        let tail = rest.dropFirst(2)
        // 「服药」也是这个音。后面紧跟着别的话时，说的多半真是吃药。
        if name.last == "药" || name.last == "要", let c = tail.first, c.isLetter { return nil }
        return clean(tail)
    }

    private static func sound(_ s: Substring) -> String {
        let m = NSMutableString(string: String(s))
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        return (m as String).lowercased()
    }

    private static func trim(_ s: inout Substring) {
        while let c = s.first, c.isWhitespace || c.isPunctuation { s = s.dropFirst() }
    }

    private static func clean(_ s: Substring) -> String {
        var s = s
        trim(&s)
        return String(s)
    }
}

/// 别的应用正在往外放声音。麦克风会把歌词和视频里的话也听进来。
enum Speakers {
    static func playing() -> Bool {
        #if DEBUG
        // 测试要哪种情形自己摆，不受这台电脑正在放什么影响。
        if ProcessInfo.processInfo.processName == "xctest" { return false }
        #endif
        guard !private_ else { return false }
        for id in list() where flag(id, kAudioProcessPropertyIsRunningOutput) && pid(id) != getpid() { return true }
        return false
    }

    /// 戴着耳机，外面的声音进不了麦克风。
    private static var private_: Bool {
        var device = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var at = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &at, 0, nil, &size, &device) == noErr else { return false }
        var source = UInt32(0)
        size = 4
        at = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device, &at, 0, nil, &size, &source) == noErr, source == 0x6864706E { return true } // 'hdpn'
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        at = address(kAudioObjectPropertyName)
        guard AudioObjectGetPropertyData(device, &at, 0, nil, &size, &name) == noErr, let text = name?.takeRetainedValue() as String? else { return false }
        return ["airpods", "headphone", "headset", "earphone", "buds", "耳机"].contains { text.lowercased().contains($0) }
    }

    private static func list() -> [AudioObjectID] {
        var at = address(kAudioHardwarePropertyProcessObjectList), size = UInt32(0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &at, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &at, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func flag(_ id: AudioObjectID, _ what: AudioObjectPropertySelector) -> Bool {
        var at = address(what), value = UInt32(0), size = UInt32(4)
        return AudioObjectGetPropertyData(id, &at, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func pid(_ id: AudioObjectID) -> pid_t {
        var at = address(kAudioProcessPropertyPID), value = pid_t(0), size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(id, &at, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}

/// 这句话该不该听。正在听的时候什么都听；待命时只认名字；外放着声音时也要先叫名字。
struct Attention {
    private var since = -1e12
    private var loudThen = false
    /// 这一句已经认定是对扶摇说的，说到一半不再改主意。
    private(set) var heeding = false

    mutating func open(loud: Bool, now: Double) { (since, loudThen) = (now, loud) }
    mutating func finish() { heeding = false }

    /// 返回要交给扶摇的话，nil 表示不是对它说的。
    mutating func hear(_ text: String, standby: Bool, asked: Bool, busy: Bool, now: Double, loud: () -> Bool) -> String? {
        if let rest = WakeName.after(text) {
            heeding = true
            open(loud: loud(), now: now)
            return rest
        }
        if heeding { return text }
        if busy || !standby, VoiceInput.interrupt(text) { return text }
        guard !standby else { return nil }
        if !asked, loud(), !(loudThen && now - since < 8000) { return nil }
        heeding = true
        return text
    }
}

extension TaskEngine {
    /// 开着麦克风待命，只等有人叫「扶摇」。
    public var standing: Bool { standby && micLive }

    /// 没有新的话了。按设置回到待命，或者关掉麦克风。
    public func rest() {
        guard micLive || micStarting, !standby else { return }
        guard Prefs.shared.standby else { return muteMic() }
        micIdle?.cancel()
        micIdle = nil
        dictation.newQuestion()
        attention.finish()
        quietDown()
        standby = true
        onRest()
    }

    /// 叫到名字，或者点了麦克风：马上接着听，不用重新开。
    func wake() {
        guard standby else { return }
        standby = false
        attention.open(loud: Speakers.playing(), now: Ledger.now)
        ledger.log("voice_wake")
        keepMic()
        onWake()
    }

    /// 打开扶摇时就待命。只在用过语音、系统也已经允许以后，不会因此弹出询问。
    public func standByIfAllowed() {
        guard Prefs.shared.standby, Prefs.shared.voiceUsed, !micLive, !micStarting,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        openMic(resting: true)
    }

    /// 改了识别语言或停顿，用新设置接着听。
    public func relisten() {
        guard micLive || micStarting else { return }
        let was = standby
        muteMic()
        openMic(resting: was)
    }

    /// 一句话没认清、换了耳机、识别慢了一步，都自己接着听，不用人再点一次。
    func recoverMic(_ error: Error) {
        let was = standby, mid = attention.heeding || hearing
        muteMic()
        let again: Bool = switch error as? Dictation.Failure {
        case .unclear, .signalLost, .overflow, .inputChanged: true
        default: false
        }
        micFaults = micFaults.filter { Ledger.now - $0 < 30_000 } + [Ledger.now]
        guard again, micFaults.count < 5 else {
            if !was { notice = Notice(kind: .attention, text: error.localizedDescription) }
            return
        }
        ledger.log("mic_again")
        if mid, !was, !busy { notice = Notice(text: L("没听清，再说一次。", "I didn’t catch that. Say it again.")) }
        let token = micEpoch
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.micEpoch == token, !self.micLive, !self.micStarting else { return }
            self.openMic(resting: was)
        }
    }
}
