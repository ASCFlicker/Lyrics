import FoundationModels
import NaturalLanguage
import OSLog
import SwiftUI
import Translation

/// Translated lyric lines for one track, keyed by line id.
struct TranslatedLyrics: Equatable {
    var trackID: String?
    var lines: [Int: String] = [:]
    /// Lines still being translated, which show a shimmer until their translation arrives.
    var pending: Set<Int> = []
    /// The translation request failed (for example, the language download was declined).
    var failed = false
}

enum LyricsTranslation {
    static let logger = Logger(subsystem: "lyrics.app", category: "Translation")

    /// Apple's on-device translation models. Since iOS 26.4, apps get Apple Intelligence's
    /// model by default on devices that have it, which is more fluent but much slower per song.
    enum Model: String, CaseIterable, Identifiable {
        /// The traditional translation models: quick, a little more literal.
        case fast
        /// Apple Intelligence: more natural phrasing, takes noticeably longer.
        case appleIntelligence

        var id: Self { self }

        var title: String {
            switch self {
            case .fast: "Fast"
            case .appleIntelligence: "Apple Intelligence"
            }
        }

        var detail: String {
            switch self {
            case .fast: "Quicker, more literal"
            case .appleIntelligence: "More natural, takes longer"
            }
        }
    }

    /// Translation source for detected lyrics, if the language is known.
    static func source(for language: NLLanguage?) -> Locale.Language? {
        guard let language, language != .undetermined else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    /// The device language, which lyrics are translated into. Not `Locale.current`: that follows
    /// the app's own localization, which is English whenever the device language isn't one the
    /// app has, so a French iPhone would get English translations (and none for English songs).
    static var target: Locale.Language {
        Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    }

    enum Availability {
        /// Unknown language, or the lyrics are already in the device language.
        case notNeeded
        /// The pair (or this device, e.g. the Simulator) isn't supported.
        case unavailable
        case available
    }

    static func availability(of models: [Model]?) -> Availability {
        guard let models else { return .notNeeded }
        return models.isEmpty ? .unavailable : .available
    }

    /// The models that can translate `language` into the device language, or `nil` when the
    /// lyrics need no translation.
    static func models(from language: NLLanguage?) async -> [Model]? {
        guard let source = source(for: language) else { return nil }
        let target = Self.target
        guard source.languageCode != target.languageCode else { return nil }

        guard #available(iOS 26.4, *) else {
            // Earlier systems only have the traditional models.
            let status = await LanguageAvailability().status(from: source, to: target)
            return status == .unsupported ? [] : [.fast]
        }
        var models: [Model] = []
        for model in Model.allCases {
            // Without Apple Intelligence, its strategy quietly uses the fast model instead.
            if model == .appleIntelligence && !SystemLanguageModel.default.isAvailable { continue }
            let status = await LanguageAvailability(preferredStrategy: strategy(for: model)).status(from: source, to: target)
            logger.info("\(model.rawValue, privacy: .public) \(source.minimalIdentifier, privacy: .public) -> \(target.minimalIdentifier, privacy: .public): \(String(describing: status), privacy: .public)")
            if status != .unsupported {
                models.append(model)
            }
        }
        return models
    }

    @available(iOS 26.4, *)
    static func strategy(for model: Model) -> TranslationSession.Strategy {
        model == .fast ? .lowLatency : .highFidelity
    }

    static func configuration(source: Locale.Language, model: Model) -> TranslationSession.Configuration {
        if #available(iOS 26.4, *) {
            return TranslationSession.Configuration(source: source, target: target, preferredStrategy: strategy(for: model))
        }
        return TranslationSession.Configuration(source: source, target: target)
    }

    /// Where translations of `source` into the device language by `model` are saved.
    static func cacheKey(source: Locale.Language, model: Model) -> String {
        "\(source.minimalIdentifier)>\(target.minimalIdentifier)|\(model.rawValue)"
    }

    /// Device language name for the menu, e.g. "English".
    static var targetLanguageName: String? {
        target.languageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier) }
    }

    // MARK: Lines

    /// The text translated for a line; translations are saved and shared by text.
    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a line has words to translate, rather than just "♪" or punctuation.
    static func isTranslatable(_ text: String) -> Bool {
        text.contains(where: \.isLetter)
    }

    /// Each distinct line worth translating, once, starting at line `start` so the lines on
    /// screen come back first. Choruses repeat, so this is usually well under the line count.
    static func texts(in lines: [LyricLine], from start: Int) -> [String] {
        let start = min(max(0, start), lines.count)
        var seen = Set<String>()
        return (lines[start...] + lines[..<start]).compactMap { line in
            let text = key(line.text)
            guard isTranslatable(text), seen.insert(text).inserted else { return nil }
            return text
        }
    }

    /// Lyrics as shown: translations by line id, plus the lines still waiting for one.
    /// Lines that come back unchanged (an English hook in a K-pop song, say) show none.
    static func lyrics(for lines: [LyricLine], trackID: String, from byText: [String: String]) -> TranslatedLyrics {
        var result = TranslatedLyrics(trackID: trackID)
        for line in lines {
            let text = key(line.text)
            if let translation = byText[text] {
                if translation.caseInsensitiveCompare(text) != .orderedSame {
                    result.lines[line.id] = translation
                }
            } else if isTranslatable(text) {
                result.pending.insert(line.id)
            }
        }
        return result
    }

    // MARK: Ahead of time

    /// Translates a song before it plays (the next one in the Spotify queue) and saves the
    /// result. Only models already on the device are used, since there's no view to ask for a
    /// download; anything that needs one waits until the song plays.
    static func prepare(lines: [LyricLine], trackID: String, language: NLLanguage?, preferred: Model) async {
        guard
            let source = source(for: language),
            let models = await models(from: language),
            let model = models.contains(preferred) ? preferred : models.first
        else {
            return
        }
        let key = cacheKey(source: source, model: model)
        let saved = await LyricsCache.shared.translations(for: trackID, key: key)
        let texts = texts(in: lines, from: 0).filter { saved[$0] == nil }
        guard !texts.isEmpty else { return }

        let session: TranslationSession
        if #available(iOS 26.4, *) {
            session = TranslationSession(installedSource: source, target: target, preferredStrategy: strategy(for: model))
        } else {
            session = TranslationSession(installedSource: source, target: target)
        }
        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
        do {
            var translations: [String: String] = [:]
            for response in try await session.translations(from: requests) {
                if let index = response.clientIdentifier.flatMap(Int.init), texts.indices.contains(index) {
                    translations[texts[index]] = response.targetText
                }
            }
            await LyricsCache.shared.addTranslations(translations, for: trackID, key: key)
            logger.info("Prepared \(translations.count) translations for the next song")
        } catch {
            logger.info("Didn't prepare the next song's translation: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Translates lyric lines on device into the user's language with Apple's Translation framework.
/// Saved translations show at once; the rest stream in, starting at the line being sung. The
/// system asks once to download a language pair the fast model doesn't have yet.
struct LyricsTranslationModifier: ViewModifier {
    let lines: [LyricLine]
    let trackID: String?
    let language: NLLanguage?
    /// `nil` turns translation off.
    let model: LyricsTranslation.Model?
    /// The line being sung, where translation starts.
    let currentIndex: Int
    @Binding var translated: TranslatedLyrics

    @State private var configuration: TranslationSession.Configuration?
    /// This track's translations so far, by line text.
    @State private var byText: [String: String] = [:]
    /// Bumped on every refresh, so a session cut short by one doesn't report a failure.
    @State private var generation = 0

    private struct Request: Equatable {
        let trackID: String?
        let lineCount: Int
        let language: NLLanguage?
        let model: LyricsTranslation.Model?
    }

    func body(content: Content) -> some View {
        content
            .translationTask(configuration) { session in
                await translate(using: session)
            }
            .task(id: Request(trackID: trackID, lineCount: lines.count, language: language, model: model)) {
                await refresh()
            }
    }

    private func refresh() async {
        generation += 1
        byText = [:]
        translated = TranslatedLyrics(trackID: trackID)
        guard let model, let trackID, !lines.isEmpty, let source = LyricsTranslation.source(for: language) else {
            configuration = nil
            return
        }

        let saved = await LyricsCache.shared.translations(for: trackID, key: LyricsTranslation.cacheKey(source: source, model: model))
        guard !Task.isCancelled else { return }
        byText = saved
        translated = LyricsTranslation.lyrics(for: lines, trackID: trackID, from: saved)
        guard !translated.pending.isEmpty else {
            configuration = nil
            return
        }

        let next = LyricsTranslation.configuration(source: source, model: model)
        if configuration == next {
            configuration?.invalidate()
        } else {
            configuration = next
        }
    }

    private func translate(using session: TranslationSession) async {
        guard let trackID, let model, let source = LyricsTranslation.source(for: language) else { return }
        let generation = generation
        let lines = lines
        // Start a line early, so the one just sung (still on screen) is included.
        let texts = LyricsTranslation.texts(in: lines, from: currentIndex - 1).filter { byText[$0] == nil }
        guard !texts.isEmpty else { return }

        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
        var fresh: [String: String] = [:]
        do {
            // Each line shows as soon as it's done, instead of the whole song at the end.
            for try await response in session.translate(batch: requests) {
                guard generation == self.generation else { break }
                guard let index = response.clientIdentifier.flatMap(Int.init), texts.indices.contains(index) else { continue }
                fresh[texts[index]] = response.targetText
                byText[texts[index]] = response.targetText
                translated = LyricsTranslation.lyrics(for: lines, trackID: trackID, from: byText)
            }
            if generation == self.generation {
                translated.pending = []
            }
        } catch {
            if generation == self.generation && !Task.isCancelled {
                // Unsupported pair, declined download, or no Translation support (e.g. the Simulator).
                LyricsTranslation.logger.error("Translation failed: \(error.localizedDescription, privacy: .public)")
                translated.pending = []
                translated.failed = translated.lines.isEmpty
            }
        }
        // Keep whatever finished, even if the song changed partway through.
        await LyricsCache.shared.addTranslations(fresh, for: trackID, key: LyricsTranslation.cacheKey(source: source, model: model))
    }
}
