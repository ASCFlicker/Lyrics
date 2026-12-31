import Foundation
import NaturalLanguage

/// Translations for the floating lyrics (the iPhone's Picture in Picture and the Mac's window).
///
/// Now Playing translates as it shows the song, and shares what it has here. The floating
/// window is often up without it, though: the iPhone app is in the background during Picture
/// in Picture, and the Mac's main window can be closed. So for a song Now Playing isn't
/// translating, this shows what's saved, and translates the rest with the languages already on
/// the device, the way the next song in the queue is prepared. A language that needs
/// downloading first waits for Now Playing, which can ask.
@MainActor
final class LyricsPiPTranslations {
    static let shared = LyricsPiPTranslations()

    /// How long a new song waits for Now Playing to start translating before this does.
    static let nowPlayingGrace: Duration = .seconds(2)

    private let coordinator = PlaybackCoordinator.shared
    /// Now Playing's translations, for whichever song it last showed.
    private var live = TranslatedLyrics() {
        didSet { cachedLines = nil }
    }
    /// The Now Playing views on screen, which translate the song themselves.
    private var nowPlaying = NowPlayingPresence()
    /// What's saved or was translated here, for `loaded`.
    private var saved: [Int: String] = [:] {
        didSet { cachedLines = nil }
    }
    /// Reuse the merge between updates. A new request and reset both clear `saved`.
    private var cachedLines: [Int: String]?
    private var loaded: Request?
    private var needsReload = false
    private var loading: Task<Void, Never>?

    typealias Request = LyricsTranslation.Input

    /// A Now Playing view came on screen or went away.
    func setNowPlayingVisible(_ visible: Bool) {
        if nowPlaying.update(visible: visible) {
            // The last one went away (the Mac's main window closed, say), maybe partway through
            // translating this song, which `load` left to it. Re-check what's saved and
            // translate the rest here without flashing out what's already showing.
            needsReload = true
        }
    }

    /// Now Playing's latest translations.
    func publish(_ translated: TranslatedLyrics) {
        live = translated
    }

    /// Translations by line id for the song playing now; empty while translation is off.
    func lines() -> [Int: String] {
        let enabled = UserDefaults.standard.bool(forKey: "showTranslation")
        guard enabled, let trackID = coordinator.track?.id, !coordinator.lines.isEmpty else {
            reset()
            return [:]
        }
        let preferred = UserDefaults.standard.string(forKey: "translationModel").flatMap(LyricsTranslation.Model.init) ?? .fast
        let request = Request(trackID: trackID, lines: coordinator.lines, languages: coordinator.lineLanguages, preferred: preferred)
        let sameRequest = request == loaded
        if !sameRequest || needsReload {
            load(request, keepingSaved: sameRequest)
        }
        if let cachedLines { return cachedLines }
        let result = Self.shown(enabled: enabled, trackID: trackID, live: live, saved: saved, request: request)
        cachedLines = result
        return result
    }

    private func reset() {
        if loading != nil || loaded != nil || needsReload || !saved.isEmpty {
            loading?.cancel()
            loading = nil
            loaded = nil
            needsReload = false
            saved = [:]
        }
    }

    /// What the window shows: Now Playing's translations when they're for `trackID`, over
    /// those saved for it.
    nonisolated static func shown(enabled: Bool, trackID: String?, live: TranslatedLyrics, saved: [Int: String], request: Request? = nil) -> [Int: String] {
        guard enabled, let trackID else { return [:] }
        guard live.trackID == trackID, live.input == request else { return saved }
        if saved.isEmpty { return live.lines }
        if live.lines.isEmpty { return saved }
        return saved.merging(live.lines) { _, live in live }
    }

    /// Whether a song is left for Now Playing to translate: only while it's on screen and
    /// already translating that song.
    nonisolated static func leavesTranslatingToNowPlaying(isVisible: Bool, liveTrackID: String?, trackID: String) -> Bool {
        isVisible && liveTrackID == trackID
    }

    private func load(_ request: Request, keepingSaved: Bool) {
        loading?.cancel()
        loaded = request
        needsReload = false
        if !keepingSaved {
            saved = [:]
        }
        let lines = request.lines
        let languages = request.languages
        loading = Task { [weak self] in
            guard let model = await LyricsTranslation.model(for: Set(languages.values), preferred: request.preferred) else {
                if !Task.isCancelled, let self, self.loaded == request { self.saved = [:] }
                return
            }
            let first = await LyricsTranslation.saved(lines: lines, trackID: request.trackID, languages: languages, model: model)
            guard !Task.isCancelled, let self, self.loaded == request else { return }
            self.saved = first.lines
            guard !first.isComplete else { return }

            // Give Now Playing, if it's on screen, the chance to translate this song itself.
            try? await Task.sleep(for: Self.nowPlayingGrace)
            guard !Task.isCancelled, self.loaded == request else { return }
            if self.live.input == request, Self.leavesTranslatingToNowPlaying(isVisible: self.nowPlaying.isVisible, liveTrackID: self.live.trackID, trackID: request.trackID) {
                return
            }
            await LyricsTranslation.prepare(lines: lines, trackID: request.trackID, languages: languages, preferred: request.preferred)
            let all = await LyricsTranslation.saved(lines: lines, trackID: request.trackID, languages: languages, model: model)
            guard !Task.isCancelled, self.loaded == request else { return }
            self.saved = all.lines
        }
    }
}

/// Counts the Now Playing views on screen. On iPad one view can appear before the one it
/// replaces goes away, so a single flag could end up wrong.
struct NowPlayingPresence: Equatable {
    private(set) var count = 0

    var isVisible: Bool { count > 0 }

    /// Counts a view coming on screen or going away. Returns whether the last one just went.
    mutating func update(visible: Bool) -> Bool {
        let wasVisible = isVisible
        count = visible ? count + 1 : max(0, count - 1)
        return wasVisible && !isVisible
    }
}

extension LyricsTranslation {
    /// The model a song is translated with, chosen as Now Playing chooses it: `preferred` if it
    /// can translate one of the song's `languages`, or else the first that can; `nil` when no
    /// line needs translating or none can.
    static func model(for languages: Set<NLLanguage>, preferred: Model) async -> Model? {
        guard let models = await models(from: languages) else { return nil }
        return models.contains(preferred) ? preferred : models.first
    }

    private static func readTranslations(trackID: String, key: String) async -> [String: String] {
        await LyricsCache.shared.translations(for: trackID, key: key)
    }

    /// The translations saved for a song by `model`, by line id, and whether every translatable
    /// text already has a saved entry (including unchanged words omitted from `lines`).
    static func saved(
        lines: [LyricLine], trackID: String, languages: [Int: NLLanguage], model: Model,
        read: (String, String) async -> [String: String] = readTranslations
    ) async -> (lines: [Int: String], isComplete: Bool) {
        let groups = groups(in: lines, languages: languages)
        var resultLines: [Int: String] = [:]
        var isComplete = true
        for group in groups {
            let saved = await read(trackID, cacheKey(source: group.source, model: model))
            if !group.texts.allSatisfy({ saved[$0] != nil }) {
                isComplete = false
            }
            let groupLines = lyrics(for: [group], waiting: [], trackID: trackID, from: [group.language: saved]).lines
            resultLines.merge(groupLines) { _, new in new }
        }
        return (resultLines, isComplete)
    }
}
