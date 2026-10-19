import NaturalLanguage
import SwiftUI
import Translation

/// Translated lyric lines for one track, keyed by line id.
struct TranslatedLyrics: Equatable {
    var trackID: String?
    var lines: [Int: String] = [:]
}

enum LyricsTranslation {
    /// Translation source for detected lyrics, if the language is known.
    static func source(for language: NLLanguage?) -> Locale.Language? {
        guard let language, language != .undetermined else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    /// True when Apple's Translation framework can translate `language` into the device language.
    static func isAvailable(from language: NLLanguage?) async -> Bool {
        guard let source = source(for: language) else { return false }
        let target = Locale.current.language
        guard source.languageCode != target.languageCode else { return false }
        return await LanguageAvailability().status(from: source, to: target) != .unsupported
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
            translated = TranslatedLyrics(trackID: trackID)
        }
    }
}
