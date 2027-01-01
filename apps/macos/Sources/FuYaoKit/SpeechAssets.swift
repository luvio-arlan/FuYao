import Foundation
import Speech

/// Asking about a language never records audio, reserves a locale or
/// downloads a model. Both backends are strictly on device.
public enum SpeechAssets {
    public enum Status: Sendable, Equatable { case available, missing, unavailable }

    enum Recognizer: Sendable {
        case standard(SpeechTranscriber)
        case compatible(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .standard(let module): module
            case .compatible(let module): module
            }
        }
    }

    enum Selection: Sendable { case automatic, standard, compatible }

    private struct Candidate: Sendable {
        let locale: Locale
        let recognizer: Recognizer
        let status: Status
    }

    /// Prefer an installed model. In English, DictationTranscriber emits
    /// earlier partials and handled continuous short commands better on the
    /// recorded fixtures. Do not download it just for that preference.
    static func useCompatibility(standard: Status, compatible: Status, english: Bool) -> Bool {
        switch (standard, compatible) {
        case (.available, .available): english
        case (.available, _), (_, .unavailable): false
        case (_, .available), (.unavailable, _): true
        case (.missing, .missing): false
        }
    }

    private static func assess(_ locale: Locale, _ recognizer: Recognizer) async -> Candidate? {
        // installedLocales may list a regional equivalent without the assets
        // for this exact module. Check what SpeechAnalyzer will actually use.
        let state = await AssetInventory.status(forModules: [recognizer.module])
        guard state != .unsupported else { return nil }
        return Candidate(locale: locale, recognizer: recognizer, status: state == .installed ? .available : .missing)
    }

    private static func select(_ language: AppLanguage, selection: Selection = .automatic) async -> Candidate? {
        let english = language.english
        var standard: Candidate?, alternative: Candidate?
        if selection != .standard, english || selection == .compatible {
            alternative = await dictation(language.locale)
            if selection == .compatible || alternative?.status == .available { return alternative }
        }
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) {
            let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                           reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            standard = await assess(locale, .standard(module))
        }
        if selection == .standard || standard?.status == .available { return standard }
        if !english { alternative = await dictation(language.locale) }
        return useCompatibility(standard: standard?.status ?? .unavailable,
                                compatible: alternative?.status ?? .unavailable, english: english)
            ? alternative : standard
    }

    private static func dictation(_ requested: Locale) async -> Candidate? {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: requested) else { return nil }
        return await assess(locale, .compatible(DictationTranscriber(locale: locale, preset: .progressiveShortDictation)))
    }

    public static func status(for language: AppLanguage) async -> Status {
        await select(language)?.status ?? .unavailable
    }

    public static func install(for language: AppLanguage) async throws {
        guard let candidate = await select(language) else { throw Dictation.Failure.unsupported }
        if candidate.status == .available { return }
        try Task.checkCancellation()
        let modules = [candidate.recognizer.module]
        if let job = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await job.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard await AssetInventory.status(forModules: modules) == .installed else { throw Dictation.Failure.noModel }
    }

    static func local(_ language: AppLanguage, selection: Selection = .automatic) async throws -> Recognizer {
        guard let candidate = await select(language, selection: selection) else { throw Dictation.Failure.unsupported }
        try Task.checkCancellation()
        guard candidate.status == .available else { throw Dictation.Failure.noModel }
        try await AssetInventory.reserve(locale: candidate.locale)
        try Task.checkCancellation()
        return candidate.recognizer
    }
}
