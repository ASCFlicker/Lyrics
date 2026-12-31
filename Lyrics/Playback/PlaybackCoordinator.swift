import Combine
import Foundation
import NaturalLanguage
import Observation
#if os(macOS)
import AppKit
#endif

/// Where the shown romanization came from.
enum RomanizationSource: Equatable {
    case onDevice
    /// `allLines` is false when some lines NetEase couldn't match use on-device romanization.
    case netEase(allLines: Bool)
}

/// A long stretch with nothing sung before the next line (the intro, or an instrumental break),
/// which the lyrics fill with dots that light up until the line starts, as Apple Music does.
struct InstrumentalBreak: Equatable {
    /// The line sung when the break ends.
    let nextIndex: Int
    /// When the break starts and ends, in seconds into the song.
    let start: TimeInterval
    let end: TimeInterval
}

/// What decides the order songs play in, besides the queue itself.
private struct PlayingOrder: Equatable {
    let shuffle: Bool
    let contextURI: String?
}

/// The position remains available to floating lyrics even while the main window is hidden.
@MainActor
final class PlaybackClock: ObservableObject {
    nonisolated let objectWillChange = ObservableObjectPublisher()
    private var isInSight = true
    private var missedTick = false
    private(set) var progressMs = 0

    func update(_ ms: Int) {
        guard ms != progressMs else { return }
        // First, as the layers of the progress bar read it as soon as they're told.
        progressMs = ms
        if isInSight { objectWillChange.send() } else { missedTick = true }
    }

    func setInSight(_ visible: Bool) {
        isInSight = visible
        if visible, missedTick {
            missedTick = false
            objectWillChange.send()
        }
    }
}

/// Only the views reading these fields follow a lyric change. Floating lyrics read the
/// latest values on their own timer, even while the main window has no use for redraws.
@Observable
@MainActor
final class SungLineState {
    @ObservationIgnored private var range = 0..<0
    @ObservationIgnored private var pause: InstrumentalBreak?
    @ObservationIgnored private var isInSight = true
    @ObservationIgnored private var missedLine = false
    @ObservationIgnored private var missedBreak = false

    var current: Range<Int> {
        access(keyPath: \.current)
        return range
    }

    var instrumentalBreak: InstrumentalBreak? {
        access(keyPath: \.instrumentalBreak)
        return pause
    }

    func update(current: Range<Int>, instrumentalBreak: InstrumentalBreak?) {
        if range != current {
            if isInSight {
                withMutation(keyPath: \.current) { range = current }
            } else {
                range = current
                missedLine = true
            }
        }
        if pause != instrumentalBreak {
            // The end of a break must stop the dots animating even out of sight.
            if isInSight || pause != nil {
                missedBreak = false
                withMutation(keyPath: \.instrumentalBreak) { pause = instrumentalBreak }
            } else {
                pause = instrumentalBreak
                missedBreak = true
            }
        }
    }

    func setInSight(_ visible: Bool) {
        isInSight = visible
        guard visible else { return }
        // Notify readers even if playback paused while the window was covered.
        if missedLine {
            missedLine = false
            withMutation(keyPath: \.current) {}
        }
        if missedBreak {
            missedBreak = false
            withMutation(keyPath: \.instrumentalBreak) {}
        }
    }
}

@MainActor
final class PlaybackCoordinator: ObservableObject {
    static let shared = PlaybackCoordinator()
    static let loadingStatus = "Loading lyrics…"
    /// Shorter gaps are just a breath between lines, and dots would only flicker.
    static let minimumBreak: TimeInterval = 4

    @Published private(set) var lines: [LyricLine] = []
    /// Lines being sung now: one, or several that share a timestamp. Between lines (the intro, an
    /// instrumental break, the outro) it's empty, positioned at the next line to be sung
    /// (`lines.count` once the last line has ended). Always `0..<0` for plain (unsynced) lyrics.
    /// Always up to date, but announced only while the app's own window is in sight; the floating
    /// lyrics read it on their own ticks.
    var current: Range<Int> { lineState.current }
    var instrumentalBreak: InstrumentalBreak? { lineState.instrumentalBreak }
    /// Someone's finger is on the progress bar: the clock and the lyrics are where it is, not where
    /// the song is.
    @Published private(set) var isScrubbing = false
    private var scrubbedMs: Int?
    @Published private(set) var lyricsStatus: String?
    /// True when loading failed for network or server reasons (never for "not found"), so the
    /// status can offer Try Again.
    @Published private(set) var canRetryLyrics = false
    /// Spotify polling error or idle message, shown when there is no track.
    @Published private(set) var playerStatus: String?
    /// Spotify has answered since sign-in, so an idle `playerStatus` is what it said.
    @Published private(set) var playerHasAnswered = false
    @Published private(set) var accountName: String?
    @Published private(set) var playbackError: String?
    /// The language most of the lyrics are in.
    @Published private(set) var lyricsLanguage: NLLanguage?
    /// Language of each line, keyed by line id; lines without letters are left out.
    @Published private(set) var lineLanguages: [Int: NLLanguage] = [:]
    /// Romanized lyrics keyed by line id; empty for Latin-script songs.
    @Published private(set) var romanizedLines: [Int: String] = [:]
    @Published private(set) var romanizationSource = RomanizationSource.onDevice
    @Published private(set) var track: Track?
    @Published private(set) var isPlaying: Bool = false
    let clock = PlaybackClock()
    private let lineState = SungLineState()

    private let player = SpotifyPlayerService.shared
    private var cancellables = Set<AnyCancellable>()
    private var ticker: Timer?
    /// The lyrics load in flight, retries included.
    private var loadTask: Task<Void, Never>?
    /// Bumped for every load, so one still in flight can't overwrite a newer one, even for the
    /// same song (A, then B, then A again).
    private var loadGeneration = 0
    /// Gets the next song in the queue ready while this one plays.
    private var upNextTask: Task<Void, Never>?
    private let readingPrefetch = Romanizer.ReadingPrefetch()

    private init() {
        #if os(macOS)
        // Covers every window, as the main one can be closed and opened again.
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.updateSight() }
            }
            .store(in: &cancellables)
        #endif

        // Songs queued in the app go to Spotify one at a time as songs end.
        UpNext.shared.follow(player, queue: .shared)

        player.$track
            .removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in
                self?.trackChanged(to: track)
            }
            .store(in: &cancellables)

        player.$statusMessage
            .removeDuplicates()
            .sink { [weak self] message in
                self?.playerStatus = message
            }
            .store(in: &cancellables)

        // What's next depends on these too, whether changed here or in Spotify.
        player.$options
            .map { options in options.map { PlayingOrder(shuffle: $0.shuffle, contextURI: $0.context?.uri) } }
            .removeDuplicates()
            .scan((before: PlayingOrder?.none, now: PlayingOrder?.none)) { ($0.now, $1) }
            .sink { change in
                if change.before != nil, change.now != nil { PlayerQueue.shared.orderChanged() }
            }
            .store(in: &cancellables)
        // Shuffle changed here is in `options` at the tap. What Spotify lists next is known only
        // once it has been told, which can be much later on a slow network.
        player.shuffleApplied
            .sink { PlayerQueue.shared.orderChanged() }
            .store(in: &cancellables)

        player.$hasAnswered
            .removeDuplicates()
            .sink { [weak self] answered in
                self?.playerHasAnswered = answered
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
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] playing in
                // `tick()` may have caught up already.
                if self?.isPlaying != playing {
                    self?.isPlaying = playing
                }
            }
            .store(in: &cancellables)

        // Revoked sessions (400/401 on token refresh) stop playback and clear caches just like a
        // manual logout, except that the songs queued in the app wait for the same person to
        // sign in again.
        SpotifyAuthService.shared.$isAuthenticated
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] authenticated in
                if !authenticated {
                    self?.stop(keepingUpNext: SpotifyAuthService.shared.sessionEnded)
                }
            }
            .store(in: &cancellables)

        // Switching accounts via "Sign in again" resets per-account caches even without logging out first.
        SpotifyAuthService.shared.$signInGeneration
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.player.signInChanged()
                Self.resetAccountState(keepingUpNext: UpNext.shared.accountID != nil)
                // Signing in again to the same account keeps the songs queued in the app.
                UpNext.shared.accountMayHaveChanged()
                Self.checkUpNextAccount()
            }
            .store(in: &cancellables)
    }

    func start() {
        player.start()
        guard ticker == nil else { return }
        if SpotifyAuthService.shared.isAuthenticated {
            Self.checkUpNextAccount()
        }
        // On the main run loop itself: a sleeping task wakes another thread each time, only to come back here.
        let ticker = Timer(fire: .now, interval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Also while a menu is open or something is being scrolled.
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    /// Stops following Spotify and forgets the account's things. `keepingUpNext` when the session
    /// ended by itself: the songs queued in the app then wait to see who signs in next, and stay
    /// if it's the same account.
    func stop(keepingUpNext: Bool = false) {
        ticker?.invalidate()
        ticker = nil
        upNextTask?.cancel()
        upNextTask = nil
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        player.stop()
        // The next sign-in may be another account. Without a known account there'd be no telling.
        let keepsUpNext = keepingUpNext && UpNext.shared.accountID != nil
        if keepsUpNext {
            UpNext.shared.accountMayHaveChanged()
        }
        Self.upNextAccountTask?.cancel()
        Self.resetAccountState(keepingUpNext: keepsUpNext)
    }

    private static func resetAccountState(keepingUpNext: Bool = false) {
        PlayService.shared.clearMessages()
        PlaylistService.shared.reset()
        PlayerQueue.shared.reset()
        if !keepingUpNext {
            UpNext.shared.reset()
        }
        LikedTracks.shared.reset()
        LibraryStore.shared.clear()
        DeviceStore.shared.reset()
        // The sheet goes with the app shell, but would come back with it after the next sign-in.
        AddToPlaylistPresenter.shared.request = nil
    }

    /// Up Next keeps its songs for the account they were queued with; this tells it whose
    /// account is signed in. While Spotify won't say, a list made with a known account waits,
    /// so this asks again, less and less often, until it knows.
    private static func checkUpNextAccount() {
        upNextAccountTask?.cancel()
        upNextAccountTask = Task {
            var attempt = 0
            while !Task.isCancelled {
                let delay = upNextAccountRetryDelay(attempt: attempt)
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                }
                guard !Task.isCancelled else { return }
                let id = await PlaylistService.shared.currentUserID()
                guard !Task.isCancelled else { return }
                UpNext.shared.signedIn(as: id)
                if !UpNext.shared.isAwaitingAccount { return }
                attempt += 1
            }
        }
    }

    private static var upNextAccountTask: Task<Void, Never>?

    /// How long to wait before try `attempt` (from 0) at learning whose account signed in: at
    /// once, then longer and longer, then every 5 minutes.
    nonisolated static func upNextAccountRetryDelay(attempt: Int) -> TimeInterval {
        let delays: [TimeInterval] = [0, 5, 15, 60]
        return attempt < delays.count ? delays[max(0, attempt)] : 300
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

    /// The song that's shown may not be the one that's playing any more.
    var isSongChanging: Bool { player.isSongChanging || PlayService.shared.isStarting }

    func seek(to positionMs: Int) {
        player.seek(to: positionMs)
        tick()
    }

    /// Shows the lyrics at `positionMs`, for as long as a finger is there; nil goes back to the song.
    func scrub(to positionMs: Int?) {
        scrubbedMs = positionMs
        if isScrubbing != (positionMs != nil) { isScrubbing = positionMs != nil }
        tick()
    }

    // MARK: Lyrics

    /// Tries loading the lyrics again now, after a network or server failure. If it fails too,
    /// the 30 s retries carry on from here.
    func retryLyrics() {
        guard canRetryLyrics, let track else { return }
        lyricsStatus = Self.loadingStatus
        loadLyrics(for: track, quickAttempts: 1)
    }

    /// Clears the last song's lyrics and starts loading this one's.
    private func trackChanged(to track: Track?) {
        upNextTask?.cancel()
        self.track = track
        isPlaying = player.isPlaying
        scrubbedMs = nil
        isScrubbing = false
        let progress = player.progressMs(clampedTo: track?.durationMs)
        clock.update(progress)
        lines = []
        lineState.update(current: 0..<0, instrumentalBreak: nil)
        lineLanguages = [:]
        lyricsLanguage = nil
        romanizedLines = [:]
        romanizationSource = .onDevice
        canRetryLyrics = false
        lyricsStatus = track == nil ? "Nothing playing" : Self.loadingStatus
        loadLyrics(for: track)
        upNextTask = Task { [weak self] in await self?.prepareUpNext(after: track) }
    }

    /// Starts loading `track`'s lyrics in place of any load still in flight.
    private func loadLyrics(for track: Track?, quickAttempts: Int = 3) {
        loadTask?.cancel()
        loadGeneration += 1
        guard let track else {
            readingPrefetch.clear()
            loadTask = nil
            return
        }
        let generation = loadGeneration
        loadTask = Task { [weak self] in
            await self?.load(track, generation: generation, quickAttempts: quickAttempts)
        }
    }

    /// After network and server failures (LRCLIB 503s under load), the first `quickAttempts`
    /// tries come a few seconds apart, then one every 30 s for as long as the song is current.
    private func load(_ track: Track, generation: Int, quickAttempts: Int) async {
        for attempt in 1... {
            do {
                // Done here rather than when parsing, so lyrics saved before it get it too.
                let fetched = try await LRCParser.markingNoteBreaks(LyricsService.shared.lyrics(for: track))
                guard generation == loadGeneration, !Task.isCancelled else { return }
                let (languages, romanized) = await readingPrefetch.reading(for: track.id, lines: fetched)
                guard generation == loadGeneration, !Task.isCancelled else { return }
                lines = fetched
                lineLanguages = languages
                romanizedLines = romanized
                lyricsLanguage = Romanizer.mainLanguage(of: fetched, languages: languages)
                canRetryLyrics = false
                lyricsStatus = fetched.isEmpty ? "No lyrics" : nil
                tick()
                await applyNetEaseRomanization(track: track, lines: fetched, generation: generation)
                return
            } catch LyricsError.notFound {
                guard generation == loadGeneration else { return }
                canRetryLyrics = false
                lyricsStatus = LyricsError.notFound.localizedDescription
                return
            } catch {
                guard generation == loadGeneration else { return }
                // Some messages end in a period, which the note after it would double up.
                let message = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let wait: Int
                if attempt < quickAttempts {
                    lyricsStatus = "\(message), retrying…"
                    wait = attempt * 3
                } else {
                    // An outage can last a while; keep trying quietly, and let Try Again skip the wait.
                    canRetryLyrics = true
                    lyricsStatus = "\(message). Trying again every 30 seconds."
                    wait = 30
                }
                try? await Task.sleep(for: .seconds(wait))
                // A cancelled sleep returns at once, so this also keeps a cancelled load from spinning.
                guard generation == loadGeneration, !Task.isCancelled else { return }
            }
        }
    }

    /// Prefers NetEase's romanization (it has Cantonese readings, for one); on-device
    /// romanization is already showing and stays for any lines NetEase can't match.
    private func applyNetEaseRomanization(track: Track, lines: [LyricLine], generation: Int) async {
        // Latin-script songs need no romanization, so their titles aren't sent to NetEase.
        guard !romanizedLines.isEmpty else { return }
        let remote = await NetEaseLyricsService.shared.romanization(for: track, lines: lines)
        guard generation == loadGeneration else { return }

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
            // Shared with the queue sheet, so an answer it just fetched is reused. A song held in
            // the app's Up Next list may come first.
            let spotify = try? await PlayerQueue.shared.upcoming(after: track.id, maxAge: 30),
            let next = QueueOrder.next(spotify: spotify, upNext: .shared),
            next.id != track.id,
            let fetched = try? await LyricsService.shared.lyrics(for: next),
            !Task.isCancelled
        else {
            return
        }

        // Note breaks renumber the lines. Use the same IDs here as when the song starts.
        let lines = LRCParser.markingNoteBreaks(fetched)
        guard !lines.isEmpty,
              let (languages, romanized) = await readingPrefetch.prepare(for: next.id, lines: lines),
              !Task.isCancelled else { return }
        // Like the playing song, Latin-script titles aren't sent to NetEase.
        if !romanized.isEmpty {
            _ = await NetEaseLyricsService.shared.romanization(for: next, lines: lines)
        }
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: "showTranslation") else { return }
        let preferred = UserDefaults.standard.string(forKey: "translationModel").flatMap(LyricsTranslation.Model.init) ?? .fast
        await LyricsTranslation.prepare(lines: lines, trackID: next.id, languages: languages, preferred: preferred)
    }

    // MARK: Position

    #if os(macOS)
    /// Looked up rather than remembered, as an app opened hidden is never told it can't be seen.
    private func updateSight() {
        let isInSight = MainWindow.isInSight
        clock.setInSight(isInSight)
        lineState.setInSight(isInSight)
    }
    #endif

    private func tick() {
        #if os(macOS)
        updateSight()
        #endif
        let progressMs = scrubbedMs ?? player.interpolatedProgressMs
        // Only changes are published, so a paused or idle screen doesn't redraw five times a second.
        clock.update(progressMs)
        if isPlaying != player.isPlaying {
            isPlaying = player.isPlaying
        }
        if track != player.track {
            track = player.track
        }

        let sung = Self.sungLines(at: progressMs, in: lines)
        lineState.update(current: sung, instrumentalBreak: breakBefore(sung))
    }

    /// The break before line `sung.lowerBound` when nothing is being sung, if it's long enough
    /// for dots.
    private func breakBefore(_ sung: Range<Int>) -> InstrumentalBreak? {
        let next = sung.lowerBound
        // Plain lyrics have no timing, and after the last line there's nothing to wait for.
        guard sung.isEmpty, lines.indices.contains(next), lines[next].isSynced else { return nil }
        // The intro starts with the song; a break, when the line before it was marked to end.
        let start = next == 0 ? 0 : (lines[next - 1].endTime ?? lines[next - 1].time)
        let end = lines[next].time
        guard end - start >= Self.minimumBreak else { return nil }
        return InstrumentalBreak(nextIndex: next, start: start, end: end)
    }

    /// The lines sung at `progressMs`, as `current` describes them. Lines are sorted by time.
    nonisolated static func sungLines(at progressMs: Int, in lines: [LyricLine]) -> Range<Int> {
        // Plain lyrics' times are evenly spaced placeholders, so there's no sung line to follow.
        guard lines.first?.isSynced == true else { return 0..<0 }

        // Find the first matching timestamp, or the end index if none match.
        func firstIndex(where matches: (TimeInterval) -> Bool) -> Int {
            var low = 0
            var high = lines.count
            while low < high {
                let mid = low + (high - low) / 2
                if matches(lines[mid].time) {
                    high = mid
                } else {
                    low = mid + 1
                }
            }
            return low
        }

        let seconds = Double(progressMs) / 1000
        let next = firstIndex { $0 > seconds }
        guard next > 0 else { return 0..<0 } // Intro
        let last = lines[next - 1]
        if let end = last.endTime, seconds >= end {
            // An instrumental break, or the outro after the last line.
            return next..<next
        }
        // Lines that share a timestamp are sung together, like a line and its translation.
        let start = firstIndex { $0 >= last.time }
        return start..<next
    }
}
