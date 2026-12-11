import Combine
import Foundation
import Observation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

/// A song queued from this app, held in its Up Next list until it's handed to Spotify: a copy of
/// the `Track` that can be saved, so the list is still there after the app is closed.
struct QueuedSong: Codable, Hashable, Identifiable, Sendable {
    /// Tells two queued copies of the same song apart.
    let id: UUID
    let trackID: String
    /// What Spotify is given to queue.
    let uri: String
    let name: String
    let durationMs: Int
    let explicit: Bool
    let artists: [ArtistRef]
    let album: AlbumRef

    struct ArtistRef: Codable, Hashable, Sendable {
        let name: String
        var id: String?
        var uri: String?
    }

    struct AlbumRef: Codable, Hashable, Sendable {
        let name: String
        var id: String?
        var uri: String?
        var images: [ImageRef]
    }

    struct ImageRef: Codable, Hashable, Sendable {
        let url: String?
        let width: Int?
        let height: Int?
    }

    init(_ track: Track, id: UUID = UUID()) {
        self.id = id
        trackID = track.id
        uri = track.playURI
        name = track.name
        durationMs = track.durationMs
        explicit = track.explicit
        artists = track.artists.map { ArtistRef(name: $0.name, id: $0.id, uri: $0.uri) }
        album = AlbumRef(
            name: track.album.name,
            id: track.album.id,
            uri: track.album.uri,
            images: track.album.images.map { ImageRef(url: $0.url, width: $0.width, height: $0.height) }
        )
    }

    /// The song as the rest of the app shows and plays it.
    var track: Track {
        Track(
            id: trackID,
            name: name,
            durationMs: durationMs,
            artists: artists.map { Artist(name: $0.name, id: $0.id, uri: $0.uri) },
            album: Album(
                name: album.name,
                images: album.images.map { SpotifyImage(url: $0.url, width: $0.width, height: $0.height) },
                id: album.id,
                uri: album.uri
            ),
            uri: uri,
            explicit: explicit
        )
    }
}

/// What `UpNext` needs to know about the player to decide when to hand a song over.
struct UpNextPlayerState: Equatable {
    /// The song loaded in Spotify, playing or paused; `nil` when nothing is.
    var track: Track?
    var isPlaying = false
    var progressMs = 0
    /// Whether the app is keeping up with Spotify (polling). It stops when the iPhone app leaves
    /// the screen, after which iOS soon suspends it.
    var isFollowing = true

    /// How long the loaded song has left.
    var remainingMs: Int? {
        track.map { max(0, $0.durationMs - progressMs) }
    }
}

/// The app's own Up Next list. Spotify's Web API can add a song to the end of its queue but can't
/// move or remove one, so songs queued from this app wait here, where they can be reordered and
/// removed, and go to Spotify one at a time: the top one is handed over shortly before the
/// playing song ends (`handOffLead`), so it plays next.
///
/// It's also handed over at once when the app stops keeping up with Spotify (the iPhone app
/// leaving the screen; iOS then suspends it), so at least that one still plays, and before the
/// app's own Next button skips, so the skip lands on it. Songs queued in Spotify itself, and the
/// album or playlist's own next songs, stay where Spotify has them.
@MainActor
@Observable
final class UpNext {
    static let shared = UpNext()

    /// How long before the playing song ends that the top song goes to Spotify: early enough
    /// for a poll's delay and Spotify's crossfade (up to 12 s), late enough to leave the song
    /// movable for as long as possible.
    nonisolated static let handOffLeadMs = 20_000
    /// How long after a hand-off Spotify's queue can be trusted to list the song, as Spotify
    /// doesn't promise to apply a queue request before the player calls that follow it.
    nonisolated static let settleTime: TimeInterval = 3

    /// The songs held, in the order they'll go to Spotify.
    private(set) var songs: [QueuedSong] = []
    /// The song most recently handed to Spotify, until it's seen playing (or found gone from
    /// Spotify's queue). The next goes only after it, so the app's songs keep their order.
    private(set) var handedOff: HandOff?
    /// Goes up with each hand-off, so an open queue loads Spotify's queue again.
    private(set) var handOffCount = 0
    /// The player as last reported.
    private(set) var player = UpNextPlayerState()

    struct HandOff: Equatable {
        let song: QueuedSong
        let at: Date
        /// The song that was playing when it was handed over: that one ending means this one
        /// is due, while that one playing again means nothing.
        let during: String?
    }

    /// Runs with whether any songs are held, so the Mac can keep polling while they are.
    @ObservationIgnored var onHoldingChanged: (@MainActor (Bool) -> Void)?
    /// Runs when Spotify's queue should be checked for a handed-off song that may have played
    /// unseen (the app coming back to the screen).
    @ObservationIgnored var onNeedsQueueCheck: (@MainActor () -> Void)?

    private let api: SpotifyAPI
    private let defaults: UserDefaults?
    private let now: () -> Date
    private let demoOverride: Bool?
    private let report: @MainActor (String) -> Void
    @ObservationIgnored private var handOffTask: Task<Bool, Never>?
    /// After a failed hand-off, when to try again.
    @ObservationIgnored private var retryAt: Date?
    /// The song whose failed hand-off was last reported, so a retry that fails too says nothing.
    @ObservationIgnored private var reportedFailure: UUID?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    private let logger = Logger(subsystem: "lyrics.app", category: "UpNext")

    nonisolated static let defaultsKey = "upNext.songs"

    init(
        api: SpotifyAPI = .shared,
        defaults: UserDefaults? = .standard,
        now: @escaping () -> Date = Date.init,
        isDemo: Bool? = nil,
        report: @escaping @MainActor (String) -> Void = { PlayService.shared.announce(error: $0) }
    ) {
        self.api = api
        self.defaults = defaults
        self.now = now
        self.demoOverride = isDemo
        self.report = report
        if let data = defaults?.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([QueuedSong].self, from: data) {
            songs = saved
        }
    }

    private var isDemo: Bool {
        if let demoOverride { return demoOverride }
        #if DEBUG
        return DemoSong.isActive
        #else
        return false
        #endif
    }

    // MARK: Editing the list

    /// Takes `track` into the list, when a song is loaded in Spotify. Returns `false` when none
    /// is: there's no song ending to hand it over before, so the caller sends it to Spotify.
    func hold(_ track: Track) -> Bool {
        guard player.track != nil else { return false }
        songs.append(QueuedSong(track))
        songsChanged()
        evaluate()
        return true
    }

    /// Moves the songs `ids` to just before `target`, or to the end when it's `nil`, keeping
    /// their order. Songs no longer held are ignored.
    func move(_ ids: [UUID], before target: UUID?) {
        let moving = Set(ids)
        let moved = songs.filter { moving.contains($0.id) }
        guard !moved.isEmpty else { return }
        var rest = songs.filter { !moving.contains($0.id) }
        let index = target.flatMap { id in rest.firstIndex { $0.id == id } } ?? rest.endIndex
        rest.insert(contentsOf: moved, at: index)
        guard rest != songs else { return }
        songs = rest
        songsChanged()
    }

    func moveUp(_ id: UUID) {
        guard let index = songs.firstIndex(where: { $0.id == id }), index > 0 else { return }
        songs.swapAt(index, index - 1)
        songsChanged()
    }

    func moveDown(_ id: UUID) {
        guard let index = songs.firstIndex(where: { $0.id == id }), index < songs.count - 1 else { return }
        songs.swapAt(index, index + 1)
        songsChanged()
    }

    func remove(_ id: UUID) {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return }
        songs.remove(at: index)
        songsChanged()
    }

    /// Takes a song out of the list to play it now.
    func take(_ id: UUID) -> QueuedSong? {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return nil }
        let song = songs.remove(at: index)
        songsChanged()
        return song
    }

    /// Forgets everything, as after logging out: the next account starts with an empty list.
    func reset() {
        handOffTask?.cancel()
        handOffTask = nil
        songs = []
        handedOff = nil
        retryAt = nil
        reportedFailure = nil
        player = UpNextPlayerState()
        songsChanged()
    }

    private func songsChanged() {
        if let data = try? JSONEncoder().encode(songs) {
            defaults?.set(data, forKey: Self.defaultsKey)
        }
        onHoldingChanged?(!songs.isEmpty)
    }

    // MARK: Following the player

    /// Takes the player's latest state, and hands the top song over if it's time. Returns the
    /// hand-off when one started.
    @discardableResult
    func update(_ state: UpNextPlayerState) -> Task<Bool, Never>? {
        let cameBack = !player.isFollowing && state.isFollowing
        player = state
        if let handedOff, let track = state.track, track.id != handedOff.during,
           track.playURI == handedOff.song.uri || track.id == handedOff.song.trackID {
            // It's playing: the next may go when this one nears its end.
            self.handedOff = nil
        }
        if cameBack, handedOff != nil {
            // It may have played while the app was suspended.
            onNeedsQueueCheck?()
        }
        return evaluate()
    }

    /// Spotify's queue as just fetched. A handed-off song missing from it was played while the
    /// app wasn't looking, or taken out in Spotify, so waiting for it would hold the rest back.
    func spotifyQueueLoaded(_ tracks: [Track], at date: Date) {
        guard let handedOff, date.timeIntervalSince(handedOff.at) >= Self.settleTime else { return }
        guard !tracks.contains(where: { $0.playURI == handedOff.song.uri }) else { return }
        self.handedOff = nil
        evaluate()
    }

    /// Before the app's Next button skips: hands the top song over now, so the skip lands on
    /// it. Returns whether one went, so the caller can give Spotify a moment before skipping.
    func handOffBeforeSkipping() async -> Bool {
        if let handOffTask {
            return await handOffTask.value
        }
        guard handedOff == nil, !songs.isEmpty, player.track != nil else { return false }
        retryAt = nil
        return await handOff().value
    }

    /// Whether the top song should go to Spotify now.
    nonisolated static func isTimeToHandOff(_ state: UpNextPlayerState, now: Date, retryAt: Date?) -> Bool {
        if let retryAt, now < retryAt { return false }
        // With nothing loaded there's no song ending, and Spotify would queue it nowhere.
        guard state.track != nil, let remaining = state.remainingMs else { return false }
        // Leaving: the app may not get to do it later.
        if !state.isFollowing { return true }
        return state.isPlaying && remaining <= handOffLeadMs
    }

    @discardableResult
    private func evaluate() -> Task<Bool, Never>? {
        guard handedOff == nil, handOffTask == nil, !songs.isEmpty else { return nil }
        guard Self.isTimeToHandOff(player, now: now(), retryAt: retryAt) else { return nil }
        return handOff()
    }

    /// Gives Spotify the top song.
    private func handOff() -> Task<Bool, Never> {
        let song = songs.removeFirst()
        songsChanged()
        handedOff = HandOff(song: song, at: now(), during: player.track?.id)
        let task = Task { [weak self, api, isDemo] () -> Bool in
            let failure: Error?
            if isDemo {
                // The demo has no Spotify to tell.
                failure = nil
            } else {
                let work = BackgroundWork.begin("Give Spotify the next song")
                do {
                    try await api.addToQueue(uri: song.uri)
                    failure = nil
                } catch {
                    failure = error
                }
                work.end()
            }
            guard let self else { return failure == nil }
            return self.finishHandOff(of: song, failure: failure, isDemo: isDemo)
        }
        handOffTask = task
        return task
    }

    private func finishHandOff(of song: QueuedSong, failure: Error?, isDemo: Bool) -> Bool {
        handOffTask = nil
        // Reset while it was on its way.
        guard handedOff?.song.id == song.id else { return failure == nil }
        guard let failure else {
            handOffCount += 1
            retryAt = nil
            reportedFailure = nil
            if isDemo {
                // The demo only ever plays its one song, so this one counts as played.
                handedOff = nil
                evaluate()
            }
            return true
        }
        handedOff = nil
        logger.error("Hand-off failed: \(failure.localizedDescription, privacy: .public)")
        switch Self.retryDelay(after: failure) {
        case .some(let delay):
            // Back on top, to go again later.
            songs.insert(song, at: 0)
            songsChanged()
            retryAt = now().addingTimeInterval(delay)
            if reportedFailure != song.id {
                reportedFailure = song.id
                report("Couldn't give Spotify your next song. \(failure.localizedDescription)")
            }
        case .none:
            // Spotify won't take this one (a local file, say); the rest can still go.
            report("Spotify couldn't queue \u{201C}\(song.name)\u{201D}. \(failure.localizedDescription)")
            evaluate()
        }
        return false
    }

    /// How long to wait before handing the song over again after `error`, or `nil` when
    /// Spotify refused this song itself and trying again won't help.
    nonisolated static func retryDelay(after error: Error) -> TimeInterval? {
        guard let error = error as? SpotifyAPIError else {
            // Offline, or the request was interrupted.
            return 10
        }
        switch error {
        case .rateLimited(let seconds):
            return TimeInterval(max(1, seconds))
        case .server(let code, _) where (400..<500).contains(code):
            return nil
        case .premiumRequired:
            return 60
        case .noActiveDevice, .unauthorized, .badResponse, .server:
            return 15
        }
    }

    // MARK: Wiring

    /// Follows `player`, and `queue`'s fetches, from app launch.
    func follow(_ player: SpotifyPlayerService, queue: PlayerQueue) {
        // A poll sets the song, its position and whether it plays one after another; waiting
        // for the run loop to settle sees them together, not a new song with the old position.
        player.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.update(UpNextPlayerState(
                    track: player.track,
                    isPlaying: player.isPlaying,
                    progressMs: player.progressMs,
                    isFollowing: player.isLive
                ))
            }
            .store(in: &cancellables)
        queue.onLoad = { [weak self] tracks, date in
            self?.spotifyQueueLoaded(tracks, at: date)
        }
        onNeedsQueueCheck = { [weak player, weak queue] in
            guard let player, let queue else { return }
            Task { _ = try? await queue.upcoming(after: player.track?.id, maxAge: 0) }
        }
        onHoldingChanged = { [weak player] holding in
            player?.keepsPollingForUpNext = holding
        }
        player.keepsPollingForUpNext = !songs.isEmpty
    }
}

/// What a queue shows after the song playing: Spotify's queue with the app's held songs where
/// they'll play. A song handed to Spotify plays after anything queued in Spotify before it, and
/// the held ones follow it; with none handed over, they come first.
enum QueueOrder {
    enum Row: Hashable, Identifiable {
        /// In Spotify's queue, at `position`, which tells copies of one song apart.
        case spotify(Track, position: Int)
        /// Handed to Spotify, but not in its queue as last fetched.
        case sent(QueuedSong)
        /// Held by the app, so it can still be moved or removed.
        case held(QueuedSong)

        var id: String {
            switch self {
            case .spotify(_, let position): "spotify-\(position)"
            case .sent(let song): "sent-\(song.id)"
            case .held(let song): "held-\(song.id)"
            }
        }

        var track: Track {
            switch self {
            case .spotify(let track, _): track
            case .sent(let song), .held(let song): song.track
            }
        }
    }

    struct Arrangement: Equatable {
        /// Fixed rows before the held songs.
        var before: [Row]
        var held: [QueuedSong]
        /// Fixed rows after them.
        var after: [Row]

        var rows: [Row] { before + held.map(Row.held) + after }
        var isEmpty: Bool { before.isEmpty && held.isEmpty && after.isEmpty }
    }

    static func arrange(spotify: [Track], held: [QueuedSong], sent: QueuedSong?) -> Arrangement {
        let spotifyRows = spotify.enumerated().map { Row.spotify($1, position: $0) }
        guard let sent else {
            return Arrangement(before: [], held: held, after: spotifyRows)
        }
        guard let index = spotify.firstIndex(where: { $0.playURI == sent.uri }) else {
            // Spotify's queue was fetched before it got there.
            return Arrangement(before: [.sent(sent)], held: held, after: spotifyRows)
        }
        return Arrangement(
            before: Array(spotifyRows[...index]),
            held: held,
            after: Array(spotifyRows[(index + 1)...])
        )
    }

    /// The song that plays next, as far as the app can tell.
    @MainActor
    static func next(spotify: [Track], upNext: UpNext) -> Track? {
        arrange(spotify: spotify, held: upNext.songs, sent: upNext.handedOff?.song).rows.first?.track
    }
}

/// Asks iOS for a little time to finish a request as the app leaves the screen; nothing on the Mac.
@MainActor
struct BackgroundWork {
    #if canImport(UIKit)
    private let id: UIBackgroundTaskIdentifier

    static func begin(_ name: String) -> BackgroundWork {
        BackgroundWork(id: UIApplication.shared.beginBackgroundTask(withName: name))
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
    }
    #else
    static func begin(_ name: String) -> BackgroundWork { BackgroundWork() }
    func end() {}
    #endif
}
