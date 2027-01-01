import Foundation
import Observation

/// 用户自己调的几样，存在本机。
@MainActor
@Observable
public final class Prefs {
    /// 走查时换一个存放处，不碰用户自己的设置。
    public static let store: UserDefaults = {
        let env = ProcessInfo.processInfo.environment
        guard env["FUYAO_SUPPORT_DIR"] != nil else { return .standard }
        #if FUYAO_DEV
        if env["FUYAO_QUIET_UI"] == "1" && env["FUYAO_PANEL_CHECK"] == "1" {
            let id = "app.fuyao.walk.panel-check"
            let fixture = UserDefaults(suiteName: id)!
            fixture.removePersistentDomain(forName: id)
            return fixture
        }
        #endif
        return UserDefaults(suiteName: "app.fuyao.walk") ?? .standard
    }()
    public static let shared = Prefs(store)

    public enum Summon: String, CaseIterable, Sendable {
        case option, control, commandShift
        public var title: String { switch self { case .option: L("⌥ 空格", "⌥ Space"); case .control: L("⌃ 空格", "⌃ Space"); case .commandShift: L("⇧⌘ 空格", "⇧⌘ Space") } }
    }

    public var search: SearchOptions {
        didSet { if let bytes = try? JSONEncoder().encode(search) { d.set(bytes, forKey: "webSearch") } }
    }
    public var language: AppLanguage {
        didSet {
            d.set(language.rawValue, forKey: "language")
            AppLanguage.apply(language)
            onLanguage()
        }
    }
    /// The voice locale can follow the interface or be chosen independently.
    public var dictationLanguage: AppLanguage { didSet { d.set(dictationLanguage.rawValue, forKey: "dictationLanguage") } }
    public enum Pause: String, CaseIterable, Sendable {
        case brief, natural, patient
        public var seconds: Double {
            switch self { case .brief: 0.38; case .natural: 0.55; case .patient: 1.45 }
        }
        public var title: String {
            switch self { case .brief: L("短", "Short"); case .natural: L("自然", "Natural"); case .patient: L("长", "Long") }
        }
    }
    public enum Idle: Int, CaseIterable, Sendable {
        case halfMinute = 30, twoMinutes = 120, manual = 0
        public var title: String {
            switch self {
            case .halfMinute: L("30 秒", "30 seconds")
            case .twoMinutes: L("2 分钟", "2 minutes")
            case .manual: L("手动关闭", "Until I stop")
            }
        }
    }
    public var speech: SpeechOutput {
        didSet { if let bytes = try? JSONEncoder().encode(speech) { d.set(bytes, forKey: "speechOutput") } }
    }
    public var pause: Pause { didSet { d.set(pause.rawValue, forKey: "speechPause") } }
    public var idle: Idle { didSet { d.set(idle.rawValue, forKey: "micTimeout") } }
    /// 不说话时也开着麦克风等人叫「扶摇」。
    public var standby: Bool { didSet { d.set(standby, forKey: "standby") } }
    /// 用过一次语音，以后打开扶摇才会自动待命。
    public var voiceUsed: Bool { didSet { if voiceUsed != oldValue { d.set(voiceUsed, forKey: "voiceUsed") } } }
    public var spokenLanguage: AppLanguage { dictationLanguage == .system ? language : dictationLanguage }
    @ObservationIgnored public var onLanguage: () -> Void = {}
    public var saveDiagnostics: Bool { didSet { d.set(saveDiagnostics, forKey: "saveDiagnostics") } }
    public var userTakeover: Bool { didSet { d.set(userTakeover, forKey: "userTakeover") } }
    public var pace: Pace { didSet { d.set(pace.rawValue, forKey: "pace") } }
    /// 动手时在屏幕上画出扶摇的指针。
    public var pointer: Bool { didSet { d.set(pointer, forKey: "pointer") } }
    /// 说的话和短回答先在屏幕中央出现，再飞回面板。
    public var center: Bool { didSet { d.set(center, forKey: "center") } }
    /// 点到别处时收成一小朵。
    public var tuck: Bool { didSet { d.set(tuck, forKey: "tuck") } }
    /// 用户开口说的时候，也开口答。
    public var speaks: Bool { didSet { d.set(speaks, forKey: "speaks") } }
    public var summon: Summon { didSet { d.set(summon.rawValue, forKey: "summon"); onSummon() } }
    /// 每次对话开头告诉模型的长期要求。
    public var notes: String { didSet { d.set(notes, forKey: "notes") } }
    @ObservationIgnored public var onSummon: () -> Void = {}
    @ObservationIgnored private let d: UserDefaults

    public init(_ store: UserDefaults) {
        d = store
        search = store.data(forKey: "webSearch").flatMap { try? JSONDecoder().decode(SearchOptions.self, from: $0) } ?? SearchOptions()
        language = store.string(forKey: "language").flatMap(AppLanguage.init) ?? .system
        dictationLanguage = store.string(forKey: "dictationLanguage").flatMap(AppLanguage.init) ?? .system
        speech = store.data(forKey: "speechOutput").flatMap { try? JSONDecoder().decode(SpeechOutput.self, from: $0) } ?? .init()
        pause = store.string(forKey: "speechPause").flatMap(Pause.init) ?? .natural
        idle = (store.object(forKey: "micTimeout") as? Int).flatMap(Idle.init) ?? .halfMinute
        standby = store.object(forKey: "standby") as? Bool ?? true
        voiceUsed = store.bool(forKey: "voiceUsed")
        saveDiagnostics = store.bool(forKey: "saveDiagnostics")
        userTakeover = store.object(forKey: "userTakeover") as? Bool ?? false
        pace = store.string(forKey: "pace").flatMap(Pace.init) ?? .even
        pointer = store.object(forKey: "pointer") as? Bool ?? true
        center = store.object(forKey: "center") as? Bool ?? true
        tuck = store.object(forKey: "tuck") as? Bool ?? true
        speaks = store.object(forKey: "speaks") as? Bool ?? false
        summon = store.string(forKey: "summon").flatMap(Summon.init) ?? .option
        notes = store.string(forKey: "notes") ?? ""
        AppLanguage.apply(language)
    }
}
