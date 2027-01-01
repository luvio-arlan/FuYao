import Foundation
import os

public enum AppLanguage: String, CaseIterable, Sendable {
    case system, chinese, english

    public var english: Bool {
        switch self {
        case .system: !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
        case .chinese: false
        case .english: true
        }
    }

    public var locale: Locale { Locale(identifier: english ? "en_US" : "zh_CN") }
    public var displayName: String {
        switch self {
        case .system: L("跟随系统", "System default")
        case .chinese: "简体中文"
        case .english: "English"
        }
    }
    // Error descriptions and speech callbacks can run outside the main actor.
    private static let active = OSAllocatedUnfairLock(initialState: AppLanguage.system.english)
    public static var usesEnglish: Bool { active.withLock { $0 } }
    static func apply(_ language: Self) { active.withLock { $0 = language.english } }
}

/// UI copy is paired at the call site. Never translate values dictated by the user.
public func L(_ zh: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String {
    AppLanguage.usesEnglish ? en() : zh()
}
