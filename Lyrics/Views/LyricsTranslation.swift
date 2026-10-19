import NaturalLanguage
import OSLog
import SwiftUI
import Translation

/// Translated lyric lines for one track, keyed by line id.
struct TranslatedLyrics: Equatable {
    var trackID: String?
    var lines: [Int: String] = [:]
    /// The translation request failed (for example, the language download was declined).
    var failed = false
}

enum LyricsTranslation {
    static let logger = Logger(subsystem: "lyrics.app", category: "Translation")

    /// Translation source for detected lyrics, if the language is known.
    static func source(for language: NLLanguage?) -> Locale.Language? {
        guard let language, language != .undetermined else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    enum Availability {
        /// Unknown language, or the lyrics are already in the device language.
        case notNeeded
        /// The pair (or this device, e.g. the Simulator) isn't supported.
        case unavailable
        case available
    }

    /// Whether Apple's Translation framework can translate `language` into the device language.
    static func availability(from language: NLLanguage?) async -> Availability {
        guard let source = source(for: language) else { return .notNeeded }
        let target = Locale.current.language
        guard source.languageCode != target.languageCode else { return .notNeeded }
        let status = await LanguageAvailability().status(from: source, to: target)
        logger.info("Availability \(source.minimalIdentifier, privacy: .public) -> \(target.minimalIdentifier, privacy: .public): \(String(describing: status), privacy: .public)")
        return status == .unsupported ? .unavailable : .available
    }

    /// Device language name for the menu, e.g. "English".
    static var targetLanguageName: String? {
        Locale.current.language.languageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier) }
    }
}

/// Translates lyric lines on device into the user's language with Apple's Translation framework.
/// The system asks once to download a language pair it doesn't have yet.
struct LyricsTranslationModifier: ViewModifier {
    let lines: [LyricLine]
    let trackID: String?
    let language: NLLanguage?
    let isEnabled: Bool
    @Binding var translated: TranslatedLyrics

    @State private var configuration: TranslationSession.Configuration?

    private struct Request: Equatable {
        let trackID: String?
        let lineCount: Int
        let language: NLLanguage?
        let isEnabled: Bool
    }

    func body(content: Content) -> some View {
        content
            .translationTask(configuration) { session in
                await translate(using: session)
            }
            .onChange(
                of: Request(trackID: trackID, lineCount: lines.count, language: language, isEnabled: isEnabled),
                initial: true
            ) {
                refresh()
            }
    }

    private func refresh() {
        translated = TranslatedLyrics(trackID: trackID)
        guard isEnabled, !lines.isEmpty, let source = LyricsTranslation.source(for: language) else {
            configuration = nil
            return
        }
        let next = TranslationSession.Configuration(source: source, target: nil)
        if configuration == next {
            configuration?.invalidate()
        } else {
            configuration = next
        }
    }

    private func translate(using session: TranslationSession) async {
        let trackID = trackID
        let requests = lines.map {
            TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.id))
        }
        do {
            let responses = try await session.translations(from: requests)
            var result: [Int: String] = [:]
            for response in responses {
                if let id = response.clientIdentifier.flatMap(Int.init) {
                    result[id] = response.targetText
                }
            }
            translated = TranslatedLyrics(trackID: trackID, lines: result)
        } catch {
            // Unsupported pair, declined download, or no Translation support (e.g. the Simulator).
            LyricsTranslation.logger.error("Translation failed: \(error.localizedDescription, privacy: .public)")
            translated = TranslatedLyrics(trackID: trackID, failed: true)
        }
    }
}
