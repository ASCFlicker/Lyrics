import Combine
import Foundation
import NaturalLanguage

/// Where the shown romanization came from.
enum RomanizationSource: Equatable {
    case onDevice
    /// `allLines` is false when some lines NetEase couldn't match use on-device romanization.
    case netEase(allLines: Bool)
}

@MainActor
final class PlaybackCoordinator: ObservableObject {
    static let shared = PlaybackCoordinator()
    static let loadingStatus = "Loading lyrics…"

    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var currentLine: LyricLine?
    @Published private(set) var previousLine: LyricLine?
    @Published private(set) var nextLine: LyricLine?
    @Published private(set) var lyricsStatus: String?
    /// Spotify polling error or idle message, shown when there is no track.
    @Published private(set) var playerStatus: String?
    @Published private(set) var accountName: String?
    @Published private(set) var playbackError: String?
    /// Detected language of the loaded lyrics.
    @Published private(set) var lyricsLanguage: NLLanguage?
    /// Romanized lyrics keyed by line id; empty for Latin-script songs.
    @Published private(set) var romanizedLines: [Int: String] = [:]
    @Published private(set) var romanizationSource = RomanizationSource.onDevice
    @Published private(set) var track: Track?
    @Published private(set) var progressMs: Int = 0
    @Published private(set) var isPlaying: Bool = false

    private let player = SpotifyPlayerService.shared
    private var cancellables = Set<AnyCancellable>()
    private var tickTask: Task<Void, Never>?
    private var loadedTrackID: String?
    /// Gets the next song in the queue ready while this one plays.
    private var upNextTask: Task<Void, Never>?

    private init() {
        player.$track
            .removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in
                self?.upNextTask?.cancel()
                Task { await self?.handleTrackChange(track) }
                self?.upNextTask = Task { await self?.prepareUpNext(after: track) }
            }
            .store(in: &cancellables)

        player.$statusMessage
            .removeDuplicates()
            .sink { [weak self] message in
                self?.playerStatus = message
            }
            .store(in: &cancellables)

        player.$accountName
            .sink { [weak self] name in
                self?.accountName = name
            }
            .store(in: &cancellables)

        player.$commandError
            .sink { [weak self] message in
                self?.playbackError = message
            }
            .store(in: &cancellables)

        player.$isPlaying
            .receive(on: RunLoop.main)
            .sink { [weak self] playing in
                self?.isPlaying = playing
            }
            .store(in: &cancellables)
    }

    func start() {
        player.start()
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        upNextTask?.cancel()
        player.stop()
    }

    // MARK: Playback control

    func togglePlayPause() {
        player.togglePlayPause()
        tick()
    }

    func skipToNext() {
        player.skipToNext()
    }

    func skipToPrevious() {
        player.skipToPrevious()
        tick()
    }

    func seek(to positionMs: Int) {
        player.seek(to: positionMs)
        tick()
    }

    private func handleTrackChange(_ track: Track?) async {
        self.track = track
        currentIndex = 0
        currentLine = nil
        previousLine = nil
        nextLine = nil
        lines = []
        lyricsLanguage = nil
        romanizedLines = [:]
        romanizationSource = .onDevice
        loadedTrackID = track?.id
        lyricsStatus = nil

        guard let track else {
            lyricsStatus = "Nothing playing"
            return
        }

        lyricsStatus = Self.loadingStatus
        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            do {
                let fetched = try await LyricsService.shared.lyrics(for: track)
                guard loadedTrackID == track.id else { return }
                lines = fetched
                lyricsLanguage = Romanizer.language(of: fetched)
                romanizedLines = Romanizer.romanize(fetched, language: lyricsLanguage)
                lyricsStatus = fetched.isEmpty ? "No lyrics" : nil
                tick()
                await applyNetEaseRomanization(track: track, lines: fetched)
                return
            } catch LyricsError.notFound {
                guard loadedTrackID == track.id else { return }
                lyricsStatus = LyricsError.notFound.localizedDescription
                return
            } catch {
                // Network or server trouble (LRCLIB 503s under load): back off and retry.
                guard loadedTrackID == track.id else { return }
                guard attempt < maxAttempts else {
                    lyricsStatus = error.localizedDescription
                    return
                }
                lyricsStatus = "\(error.localizedDescription), retrying…"
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 3_000_000_000)
                guard loadedTrackID == track.id else { return }
            }
        }
    }

    /// Prefers NetEase's romanization (it has Cantonese readings, for one); on-device
    /// romanization is already showing and stays for any lines NetEase can't match.
    private func applyNetEaseRomanization(track: Track, lines: [LyricLine]) async {
        // Latin-script songs need no romanization, so their titles aren't sent to NetEase.
        guard !romanizedLines.isEmpty else { return }
        let remote = await NetEaseLyricsService.shared.romanization(for: track, lines: lines)
        guard loadedTrackID == track.id else { return }

        let matched = remote.filter { romanizedLines[$0.key] != nil }
        // Below half coverage it's likely a different version; keep one consistent system.
        guard matched.count * 2 >= romanizedLines.count else { return }

        var merged = romanizedLines.merging(matched) { _, netEase in netEase }
        let isChinese = lyricsLanguage == .traditionalChinese || lyricsLanguage == .simplifiedChinese
        if isChinese, merged.count > matched.count, !Romanizer.readingsAgree(romanizedLines, matched) {
            // NetEase reads this song in Cantonese, so Mandarin pinyin on the lines it
            // couldn't match would be wrong; leave those lines without romanization.
            merged = matched
        }
        romanizationSource = .netEase(allLines: merged.count == matched.count)
        romanizedLines = merged
    }

    /// Fetches the next queued song's lyrics and romanization, then translates it if translation
    /// is on, so it's all saved and shows the moment that song starts.
    private func prepareUpNext(after track: Track?) async {
        guard let track else { return }
        #if DEBUG
        if DemoSong.isActive { return }
        #endif
        // Let this song's own lyrics and translation go first.
        try? await Task.sleep(for: .seconds(20))
        guard
            !Task.isCancelled,
            let next = try? await SpotifyAPI.shared.queue().first,
            next.id != track.id,
            let lines = try? await LyricsService.shared.lyrics(for: next),
            !lines.isEmpty,
            !Task.isCancelled
        else {
            return
        }

        let language = Romanizer.language(of: lines)
        // Like the playing song, Latin-script titles aren't sent to NetEase.
        if !Romanizer.romanize(lines, language: language).isEmpty {
            _ = await NetEaseLyricsService.shared.romanization(for: next, lines: lines)
        }
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: "showTranslation") else { return }
        let preferred = UserDefaults.standard.string(forKey: "translationModel").flatMap(LyricsTranslation.Model.init) ?? .fast
        await LyricsTranslation.prepare(lines: lines, trackID: next.id, language: language, preferred: preferred)
    }

    private func tick() {
        progressMs = player.interpolatedProgressMs
        isPlaying = player.isPlaying
        track = player.track

        guard !lines.isEmpty else {
            currentLine = nil
            previousLine = nil
            nextLine = nil
            return
        }

        let seconds = Double(progressMs) / 1000.0
        var index = 0
        // Plain lyrics' times are evenly spaced placeholders, so there's no sung line to follow.
        for (i, line) in lines.enumerated() where line.isSynced {
            if line.time <= seconds {
                index = i
            } else {
                break
            }
        }

        if index != currentIndex || currentLine == nil {
            currentIndex = index
            currentLine = lines[index]
            previousLine = index > 0 ? lines[index - 1] : nil
            nextLine = index + 1 < lines.count ? lines[index + 1] : nil
        }
    }
}
