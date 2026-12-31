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
    /// A translation request failed during this song (for example, a language download was
    /// declined), which the view mentions briefly.
    var failed = false
    /// The exact input that produced the live lines shared with floating lyrics.
    var input: LyricsTranslation.Input?

    /// Resolve every occurrence in one publication, even when the translation is hidden.
    mutating func apply(_ translation: String, for text: String, to lineIDs: [Int]) {
        let visible = translation.caseInsensitiveCompare(text) == .orderedSame ? nil : translation
        for id in lineIDs {
            pending.remove(id)
            lines[id] = visible
        }
    }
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

    /// The source for lines in `language`, or `nil` when they need no translation: the language
    /// is unknown, or it's the device language (an English hook on an English iPhone).
    private static func neededSource(for language: NLLanguage, into target: Locale.Language) -> Locale.Language? {
        guard let source = source(for: language), source.languageCode != target.languageCode else { return nil }
        return source
    }

    /// The device language, which lyrics are translated into. Not `Locale.current`: that follows
    /// the app's own localization, which is English whenever the device language isn't one the
    /// app has, so a French iPhone would get English translations (and none for English songs).
    static var target: Locale.Language {
        Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    }

    enum Availability {
        /// No line needs translating: each is in the device language or an unknown one.
        case notNeeded
        /// None of the song's language pairs is supported (or this device, e.g. the Simulator, isn't).
        case unavailable
        case available
    }

    static func availability(of models: [Model]?) -> Availability {
        guard let models else { return .notNeeded }
        return models.isEmpty ? .unavailable : .available
    }

    /// The models that can translate at least one of a song's line `languages` into the device
    /// language, in `Model.allCases` order: `nil` when no line needs translation, and empty when
    /// none of the pairs it needs is supported.
    static func models(from languages: Set<NLLanguage>) async -> [Model]? {
        let target = Self.target
        let sources = languages.compactMap { neededSource(for: $0, into: target) }
        guard !sources.isEmpty else { return nil }

        var models: [Model] = []
        for model in Model.allCases {
            for source in sources {
                if await canTranslate(source, with: model) {
                    models.append(model)
                    break
                }
            }
        }
        return models
    }

    /// Whether `model` can translate `source` into the device language, after a download if need be.
    static func canTranslate(_ source: Locale.Language, with model: Model) async -> Bool {
        let target = Self.target
        guard #available(iOS 26.4, macOS 26.4, *) else {
            // Earlier systems only have the traditional models.
            guard model == .fast else { return false }
            return await LanguageAvailability().status(from: source, to: target) != .unsupported
        }
        // Without Apple Intelligence, its strategy quietly uses the fast model instead.
        if model == .appleIntelligence && !SystemLanguageModel.default.isAvailable { return false }
        let status = await LanguageAvailability(preferredStrategy: strategy(for: model)).status(from: source, to: target)
        logger.info("\(model.rawValue, privacy: .public) \(source.minimalIdentifier, privacy: .public) -> \(target.minimalIdentifier, privacy: .public): \(String(describing: status), privacy: .public)")
        return status != .unsupported
    }

    /// Whether `source` can be translated right now, with nothing left to download.
    static func isInstalled(_ source: Locale.Language, for model: Model) async -> Bool {
        guard #available(iOS 26.4, macOS 26.4, *) else {
            return await LanguageAvailability().status(from: source, to: target) == .installed
        }
        return await LanguageAvailability(preferredStrategy: strategy(for: model)).status(from: source, to: target) == .installed
    }

    // MARK: When it goes wrong

    /// What to do about a language whose translation stopped before its last line.
    enum Recovery: Equatable {
        /// Start it again, for the lines still missing.
        case tryAgain
        /// Go without it for this song.
        case skipForSong
        /// Go without it for later songs too, until the model changes or translation is turned
        /// off and on.
        case skipFromNowOn
    }

    /// Times a song's translation starts again before giving up.
    static let maxRestarts = 2

    /// A language that isn't on the device failed because its download was declined or can't be
    /// had, and asking again with every song would be a nuisance. One that is on the device
    /// failed in passing (the app went to the background, say), so later songs still try it.
    static func recovery(isInstalled: Bool, restarts: Int) -> Recovery {
        guard isInstalled else { return .skipFromNowOn }
        return restarts < maxRestarts ? .tryAgain : .skipForSong
    }

    /// How long the next line may take before the session is taken to be stuck: now and then one
    /// stops partway without an error or an end, which left the rest of the song waiting.
    static func stallLimit(for model: Model) -> Duration {
        switch model {
        case .fast: .seconds(10)
        case .appleIntelligence: .seconds(45)
        }
    }

    @available(iOS 26.4, macOS 26.4, *)
    static func strategy(for model: Model) -> TranslationSession.Strategy {
        model == .fast ? .lowLatency : .highFidelity
    }

    static func configuration(source: Locale.Language, model: Model) -> TranslationSession.Configuration {
        if #available(iOS 26.4, macOS 26.4, *) {
            return TranslationSession.Configuration(source: source, target: target, preferredStrategy: strategy(for: model))
        }
        return TranslationSession.Configuration(source: source, target: target)
    }

    /// The configuration to translate `source` with `model`, made so `translationTask` runs it.
    ///
    /// `translationTask` only runs when its configuration differs from the last one it ran, and
    /// going to nil in between doesn't count. So the next song in the same language (one Chinese
    /// song after another) got a configuration equal to the last song's and was never
    /// translated: its lines waited forever, and only songs prepared ahead of time showed
    /// translations. The same language as `last` reuses it, invalidated, which bumps its version.
    static func configuration(source: Locale.Language, model: Model, after last: TranslationSession.Configuration?) -> TranslationSession.Configuration {
        let fresh = configuration(source: source, model: model)
        guard var last, sameSession(last, fresh) else { return fresh }
        last.invalidate()
        return last
    }

    /// Whether two configurations translate the same pair the same way, whatever their version.
    static func sameSession(_ a: TranslationSession.Configuration, _ b: TranslationSession.Configuration) -> Bool {
        var a = a
        var b = b
        // Bring both to the same version, so only what they translate is compared.
        while a.version < b.version { a.invalidate() }
        while b.version < a.version { b.invalidate() }
        return a == b
    }

    /// Where translations of `source` into the device language by `model` are saved.
    static func cacheKey(source: Locale.Language, model: Model) -> String {
        "\(source.minimalIdentifier)>\(target.minimalIdentifier)|\(model.rawValue)"
    }

    /// Device language name for the menu, e.g. "English".
    static var targetLanguageName: String? {
        target.languageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier) }
    }

    struct Input: Equatable {
        let trackID: String
        let lines: [LyricLine]
        let languages: [Int: NLLanguage]
        let preferred: Model
    }

    typealias Translations = [NLLanguage: [String: String]]

    // MARK: Lines

    /// A song's lines in one language that needs translating, which share one session and one
    /// place in the cache.
    struct SourceGroup {
        let language: NLLanguage
        let source: Locale.Language
        /// The lines with words to translate, in song order.
        var lines: [LyricLine]

        /// The distinct texts to translate, as `key(_:)` gives them.
        var texts: Set<String> {
            Set(lines.map { LyricsTranslation.key($0.text) })
        }

        /// One request can cover repeated lines, but only within this language.
        var lineIDsByText: [String: [Int]] {
            var ids: [String: [Int]] = [:]
            for line in lines {
                ids[LyricsTranslation.key(line.text), default: []].append(line.id)
            }
            return ids
        }
    }

    /// The lines that need translating, by language, in order of first appearance: lines in a
    /// known language other than the device's, with words to translate. Lines in the device
    /// language, or without a language, are left out.
    static func groups(in lines: [LyricLine], languages: [Int: NLLanguage]) -> [SourceGroup] {
        let target = Self.target
        var groups: [SourceGroup] = []
        var positions: [NLLanguage: Int] = [:]
        for line in lines {
            guard
                let language = languages[line.id],
                isTranslatable(line.text),
                let source = neededSource(for: language, into: target)
            else {
                continue
            }
            if let position = positions[language] {
                groups[position].lines.append(line)
            } else {
                positions[language] = groups.count
                groups.append(SourceGroup(language: language, source: source, lines: [line]))
            }
        }
        return groups
    }

    /// `groups` in the order they're translated: the language of line `start` (or of the next
    /// line after it that needs translating) first, so the lines on screen come back first, then
    /// the rest by number of lines.
    static func ordered(_ groups: [SourceGroup], from start: Int, in lines: [LyricLine]) -> [SourceGroup] {
        let start = min(max(0, start), lines.count)
        var languageOfLine: [Int: NLLanguage] = [:]
        for group in groups {
            for line in group.lines {
                languageOfLine[line.id] = group.language
            }
        }
        let sung = lines[start...].lazy.compactMap { languageOfLine[$0.id] }.first
        return groups.enumerated().sorted { a, b in
            let aSung = a.element.language == sung
            let bSung = b.element.language == sung
            if aSung != bSung { return aSung }
            if a.element.lines.count != b.element.lines.count {
                return a.element.lines.count > b.element.lines.count
            }
            return a.offset < b.offset
        }
        .map { $0.element }
    }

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

    /// Lyrics as shown: translations by line id, plus the lines of `waiting` languages still
    /// without one. Lines that come back unchanged (just a name, say) show none.
    static func lyrics(for groups: [SourceGroup], waiting: Set<NLLanguage>, trackID: String, from translations: Translations) -> TranslatedLyrics {
        var result = TranslatedLyrics(trackID: trackID)
        for group in groups {
            for line in group.lines {
                let text = key(line.text)
                if let translation = translations[group.language]?[text] {
                    if translation.caseInsensitiveCompare(text) != .orderedSame {
                        result.lines[line.id] = translation
                    }
                } else if waiting.contains(group.language) {
                    result.pending.insert(line.id)
                }
            }
        }
        return result
    }

    // MARK: Ahead of time

    /// Translates a song before it plays (the next one in the Spotify queue) and saves the
    /// result, each language under its own key. Only models already on the device are used,
    /// since there's no view to ask for a download; any language that needs one waits until
    /// the song plays.
    static func prepare(lines: [LyricLine], trackID: String, languages: [Int: NLLanguage], preferred: Model) async {
        let sourceGroups = groups(in: lines, languages: languages)
        // One model for the whole song, chosen as the view chooses it.
        guard
            let models = await models(from: Set(sourceGroups.map(\.language))),
            let model = models.contains(preferred) ? preferred : models.first
        else {
            return
        }

        for group in sourceGroups {
            // The queue moved on (this song started, say), and the view takes it from here.
            guard !Task.isCancelled else { return }
            let key = cacheKey(source: group.source, model: model)
            let saved = await LyricsCache.shared.translations(for: trackID, key: key)
            let texts = texts(in: group.lines, from: 0).filter { saved[$0] == nil }
            guard !texts.isEmpty else { continue }

            let session: TranslationSession
            if #available(iOS 26.4, macOS 26.4, *) {
                session = TranslationSession(installedSource: group.source, target: target, preferredStrategy: strategy(for: model))
            } else {
                session = TranslationSession(installedSource: group.source, target: target)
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
                logger.info("Prepared \(translations.count) translations from \(group.source.minimalIdentifier, privacy: .public) for the next song")
            } catch {
                // Usually a language that isn't downloaded yet; the others still go ahead.
                logger.info("Didn't prepare the next song's translation from \(group.source.minimalIdentifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// Translates lyric lines on device into the user's language with Apple's Translation framework.
/// Saved translations show at once; the rest stream in one language at a time, starting with the
/// one being sung and at the line being sung. The system asks once to download a language pair
/// the model doesn't have yet.
struct LyricsTranslationModifier: ViewModifier {
    let lines: [LyricLine]
    let trackID: String?
    /// Each line's language, by line id.
    let languages: [Int: NLLanguage]
    /// `nil` turns translation off. Every language in the song uses this one.
    let model: LyricsTranslation.Model?
    let preferred: LyricsTranslation.Model
    /// The line being sung (or the next one, between lines), where translation starts. Asked for only then,
    /// so a new line doesn't have all of this gone through again.
    let currentIndex: @MainActor () -> Int
    @Binding var translated: TranslatedLyrics

    @State private var configuration: TranslationSession.Configuration?
    /// The last configuration made for each language and model, by cache key, kept after
    /// `configuration` goes back to nil, so the next one is never equal to one that ran. Not only
    /// the very last: `translationTask` may never have seen it, if its song was skipped at once.
    @State private var lastConfigurations: [String: TranslationSession.Configuration] = [:]
    /// This song's languages to translate, in the order they're translated.
    @State private var groups: [LyricsTranslation.SourceGroup] = []
    /// This song's languages that failed earlier, which show only what's already saved.
    @State private var skippedGroups: [LyricsTranslation.SourceGroup] = []
    /// The language `configuration` is for; `nil` once every language is done.
    @State private var activeLanguage: NLLanguage?
    /// Identical words in different source languages can have different meanings.
    @State private var translations: LyricsTranslation.Translations = [:]
    /// Cache keys of languages whose translation failed (a declined download, say). Later songs
    /// only show what's saved for them until the model changes, so turning translation off and
    /// on tries again.
    @State private var failedSources: Set<String> = []
    /// Bumped on every refresh and restart, so a session cut short by one doesn't report a
    /// failure.
    @State private var generation = 0
    /// How often this song's translation has started again after stopping early.
    @State private var restarts = 0
    /// Waits for the next line, to start again if the session is stuck.
    @State private var stallWatch: Task<Void, Never>?

    struct Request: Equatable {
        let trackID: String?
        let lines: [LyricLine]
        let languages: [Int: NLLanguage]
        let model: LyricsTranslation.Model?
        var preferred: LyricsTranslation.Model = .fast
    }

    func body(content: Content) -> some View {
        content
            .translationTask(configuration) { session in
                await translate(using: session)
            }
            .task(id: Request(trackID: trackID, lines: lines, languages: languages, model: model, preferred: preferred)) {
                await refresh()
            }
            .onChange(of: model) { oldModel, newModel in
                forgetFailures(from: oldModel, to: newModel)
            }
            .onDisappear { stallWatch?.cancel() }
    }

    /// Lets failed languages be tried again when the model changes or translation is turned off.
    /// Not when the model is `nil` only because the next song hasn't loaded yet: later songs
    /// skip what failed.
    private func forgetFailures(from oldModel: LyricsTranslation.Model?, to newModel: LyricsTranslation.Model?) {
        let switched = oldModel != nil && newModel != nil
        let turnedOff = newModel == nil && !LyricsTranslation.groups(in: lines, languages: languages).isEmpty
        if switched || turnedOff {
            failedSources = []
        }
    }

    private func refresh() async {
        generation += 1
        restarts = 0
        stallWatch?.cancel()
        translations = [:]
        groups = []
        skippedGroups = []
        activeLanguage = nil
        translated = TranslatedLyrics(trackID: trackID)
        guard let model, let trackID, !lines.isEmpty else {
            configuration = nil
            return
        }

        var usable: [LyricsTranslation.SourceGroup] = []
        var skipped: [LyricsTranslation.SourceGroup] = []
        var saved: LyricsTranslation.Translations = [:]
        for group in LyricsTranslation.groups(in: lines, languages: languages) {
            let key = LyricsTranslation.cacheKey(source: group.source, model: model)
            // A language that failed for an earlier song isn't asked for again, but what's
            // already saved for it still shows.
            let failed = failedSources.contains(key)
            if !failed {
                // The model was chosen for the whole song, so it may not do this language; those
                // lines go without rather than failing.
                guard await LyricsTranslation.canTranslate(group.source, with: model) else { continue }
            }
            let groupSaved = await LyricsCache.shared.translations(for: trackID, key: key)
            for text in group.texts {
                if let translation = groupSaved[text] {
                    saved[group.language, default: [:]][text] = translation
                }
            }
            if failed {
                skipped.append(group)
            } else {
                usable.append(group)
            }
        }
        guard !Task.isCancelled else { return }
        groups = LyricsTranslation.ordered(usable, from: currentIndex(), in: lines)
        skippedGroups = skipped
        translations = saved
        startGroup(from: 0, model: model, trackID: trackID)
    }

    /// Starts on the first language from `index` on that still has lines to translate, or ends
    /// this song's translation when none does.
    private func startGroup(from index: Int, model: LyricsTranslation.Model, trackID: String) {
        let next = groups.dropFirst(index).first { group in
            group.lines.contains { translations[group.language]?[LyricsTranslation.key($0.text)] == nil }
        }
        activeLanguage = next?.language
        show(trackID: trackID)
        guard let next else {
            configuration = nil
            return
        }

        let key = LyricsTranslation.cacheKey(source: next.source, model: model)
        let nextConfiguration = LyricsTranslation.configuration(source: next.source, model: model, after: lastConfigurations[key])
        lastConfigurations[key] = nextConfiguration
        configuration = nextConfiguration
    }

    /// Shows the translations so far. Lines of the language being translated, and of those
    /// queued after it, shimmer until theirs arrives; skipped languages never wait.
    private func show(trackID: String) {
        let active = groups.firstIndex { $0.language == activeLanguage } ?? groups.count
        let waiting = Set(groups[active...].map(\.language))
        var shown = LyricsTranslation.lyrics(for: groups + skippedGroups, waiting: waiting, trackID: trackID, from: translations)
        shown.input = .init(trackID: trackID, lines: lines, languages: languages, preferred: preferred)
        shown.failed = translated.failed
        translated = shown
    }

    private func translate(using session: TranslationSession) async {
        guard
            let trackID,
            let model,
            let groupIndex = groups.firstIndex(where: { $0.language == activeLanguage })
        else {
            return
        }
        let group = groups[groupIndex]
        let key = LyricsTranslation.cacheKey(source: group.source, model: model)
        let generation = generation
        let lineIDs = group.lineIDsByText
        // Start a line early, so the one just sung (still on screen) is included.
        let texts = LyricsTranslation.texts(in: lines, from: currentIndex() - 1).filter {
            lineIDs[$0] != nil && translations[group.language]?[$0] == nil
        }
        guard !texts.isEmpty else {
            startGroup(from: groupIndex + 1, model: model, trackID: trackID)
            return
        }

        // With a language still to download, the system is asking first, which can take any time.
        let isInstalled = await LyricsTranslation.isInstalled(group.source, for: model)
        guard generation == self.generation, !Task.isCancelled else { return }
        if isInstalled {
            watchForStall(in: groupIndex, model: model, trackID: trackID)
        }

        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
        var fresh: [String: String] = [:]
        var recovery: LyricsTranslation.Recovery?
        do {
            // Each line shows as soon as it's done, instead of the whole song at the end.
            for try await response in session.translate(batch: requests) {
                guard generation == self.generation else { break }
                guard let index = response.clientIdentifier.flatMap(Int.init), texts.indices.contains(index) else { continue }
                let text = texts[index]
                guard let ids = lineIDs[text] else { continue }
                fresh[text] = response.targetText
                translations[group.language, default: [:]][text] = response.targetText
                translated.apply(response.targetText, for: text, to: ids)
                watchForStall(in: groupIndex, model: model, trackID: trackID)
            }
        } catch {
            if generation == self.generation && !Task.isCancelled {
                LyricsTranslation.logger.error("Translation from \(group.source.minimalIdentifier, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                let isInstalled = await LyricsTranslation.isInstalled(group.source, for: model)
                recovery = LyricsTranslation.recovery(isInstalled: isInstalled, restarts: restarts)
            }
        }
        // Keep whatever finished, even if the song changed partway through.
        await LyricsCache.shared.addTranslations(fresh, for: trackID, key: key)
        // Then the next language, unless a refresh started over meanwhile.
        guard generation == self.generation else { return }
        stallWatch?.cancel()
        if Task.isCancelled {
            activeLanguage = nil
            show(trackID: trackID)
            return
        }
        switch recovery {
        case .tryAgain:
            restart(from: groupIndex, model: model, trackID: trackID)
        case .skipForSong, .skipFromNowOn:
            // Its lines stop waiting.
            if recovery == .skipFromNowOn { failedSources.insert(key) }
            translated.failed = true
            startGroup(from: groupIndex + 1, model: model, trackID: trackID)
        case nil:
            startGroup(from: groupIndex + 1, model: model, trackID: trackID)
        }
    }

    /// Translates what's still missing, from the language at `index` on, with a new session.
    private func restart(from index: Int, model: LyricsTranslation.Model, trackID: String) {
        restarts += 1
        generation += 1
        startGroup(from: index, model: model, trackID: trackID)
    }

    /// Starts over, or gives up, if no line arrives for a while. Called again as each one does.
    private func watchForStall(in groupIndex: Int, model: LyricsTranslation.Model, trackID: String) {
        let generation = generation
        stallWatch?.cancel()
        stallWatch = Task {
            try? await Task.sleep(for: LyricsTranslation.stallLimit(for: model))
            guard !Task.isCancelled, generation == self.generation, groups.indices.contains(groupIndex) else { return }
            let group = groups[groupIndex]
            LyricsTranslation.logger.error("Translation from \(group.source.minimalIdentifier, privacy: .public) stopped partway")
            // The stuck session may never end to save these itself.
            let done = translations[group.language] ?? [:]
            await LyricsCache.shared.addTranslations(done, for: trackID, key: LyricsTranslation.cacheKey(source: group.source, model: model))
            guard !Task.isCancelled, generation == self.generation else { return }
            if LyricsTranslation.recovery(isInstalled: true, restarts: restarts) == .tryAgain {
                restart(from: groupIndex, model: model, trackID: trackID)
            } else {
                self.generation += 1
                translated.failed = true
                startGroup(from: groupIndex + 1, model: model, trackID: trackID)
            }
        }
    }
}
