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
    /// A podcast episode is playing. The app isn't told which or how long it is, so `track` is
    /// `nil`, but songs can be queued behind it.
    var isPlayingEpisode = false
    var isPlaying = false
    var progressMs = 0
    /// Whether the app is keeping up with Spotify (polling). It stops when the iPhone app leaves
    /// the screen, after which iOS soon suspends it.
    var isFollowing = true

    /// Whether Spotify has something to queue songs behind.
    var canQueue: Bool { track != nil || isPlayingEpisode }

    /// How long the loaded song has left.
    var remainingMs: Int? {
        track.map { max(0, $0.durationMs - progressMs) }
    }
}

/// What `UpNext` follows: the app's player (`SpotifyPlayerService`), or a stand-in in tests.
@MainActor
protocol UpNextPlayer: ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    var track: Track? { get }
    var isPlayingEpisode: Bool { get }
    var isPlaying: Bool { get }
    /// Where the song is now, counted on from the last poll.
    var interpolatedProgressMs: Int { get }
    /// Whether the app is keeping up with Spotify (polling).
    var isLive: Bool { get }
    /// Sends for every poll, for a player that doesn't announce the ones that change nothing.
    var polled: PassthroughSubject<Void, Never> { get }
    /// Set while Up Next needs the Mac app to keep polling with its window out of sight.
    var keepsPollingForUpNext: Bool { get set }
}

extension UpNextPlayer {
    /// Never sends, for a player whose `objectWillChange` tells of every poll.
    var polled: PassthroughSubject<Void, Never> { PassthroughSubject() }
}

extension SpotifyPlayerService: UpNextPlayer {}

/// The app's own Up Next list. Spotify's Web API can add a song to the end of its queue but can't
/// move or remove one, so songs queued from this app wait here, where they can be reordered and
/// removed, and go to Spotify one at a time: the top one is handed over shortly before the
/// playing song ends (`handOffLead`), so it plays next.
///
/// It's also handed over at once when the app stops keeping up with Spotify (the iPhone app
/// leaving the screen, after which iOS suspends it; the Mac app quitting, or its Mac going to
/// sleep) or while a podcast episode plays, whose end the app can't see coming, so at least that
/// one still plays, and before the app's own Next button skips, so the skip lands on it. Podcast episodes, which the list can't
/// hold, go to Spotify straight away, but only once every held song has gone ahead of them
/// (`handOffAll`). The album or playlist's own next songs stay where Spotify has them, and so
/// do songs queued in the Spotify app; those play before a held song, as Spotify adds each
/// song it's given to the end of what's queued there.
@MainActor
@Observable
final class UpNext {
    static let shared = UpNext(defaults: storage(isDemo: isDemoLaunch))

    /// Where the list is saved: nowhere for `-DemoSong` launches, whose made-up songs mustn't
    /// reach a real run's list (and be sent to Spotify), nor use up a real run's songs.
    nonisolated static func storage(isDemo: Bool) -> UserDefaults? {
        isDemo ? nil : .standard
    }

    private static var isDemoLaunch: Bool {
        #if DEBUG
        DemoSong.isActive
        #else
        false
        #endif
    }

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
    /// The songs in Spotify's queue when last fetched since the song changed.
    private var spotifyQueue: [String] = []
    /// Goes up with each hand-off, so an open queue loads Spotify's queue again.
    private(set) var handOffCount = 0
    /// The player as last reported.
    private(set) var player = UpNextPlayerState()
    /// The Spotify account the list was made with; another account signing in starts afresh.
    private(set) var accountID: String?

    struct HandOff: Equatable {
        let song: QueuedSong
        /// When Spotify took it (when it was sent, while it's on its way).
        var at: Date
        /// The song that was playing when it was handed over: that one ending means this one
        /// is due, while that one playing again means nothing.
        let during: String?
        /// A skip from the app's Next button already lands on it, so another skip moves past it.
        var isSkippedTo: Bool
    }

    /// Runs with whether the player should keep polling for the list, so the Mac can keep
    /// polling with its window out of sight while songs are held.
    @ObservationIgnored var onNeedsPlayerChanged: (@MainActor (Bool) -> Void)?
    /// Runs when Spotify's queue should be checked for a handed-off song that may have played
    /// unseen (the app coming back to the screen, or another song starting first).
    @ObservationIgnored var onNeedsQueueCheck: (@MainActor () -> Void)?

    private let api: SpotifyAPI
    private let defaults: UserDefaults?
    private let now: () -> Date
    private let demoOverride: Bool?
    private let report: @MainActor (String) -> Void
    @ObservationIgnored private var handOffTask: Task<Bool, Never>?
    /// Goes up on `reset`, so a hand-off that was on its way then is ignored when it ends.
    @ObservationIgnored private var generation = 0
    /// After a failed hand-off, when to try again.
    @ObservationIgnored private var retryAt: Date?
    /// The song whose failed hand-off was last reported, so a retry that fails too says nothing.
    @ObservationIgnored private var reportedFailure: UUID?
    /// Spotify said queueing needs Premium: new songs go to Spotify directly, which says so.
    @ObservationIgnored private var premiumRequired = false
    /// From a new sign-in until it's known whose account it is: the songs held before it, the
    /// earlier account's. Nothing goes to Spotify meanwhile, in case it's someone else's; songs
    /// held since are the new account's, and stay if it is. Saved, so a sign-in the app quits
    /// before checking still waits at the next launch. `nil` when no sign-in waits.
    @ObservationIgnored private var heldBeforeSignIn: Set<UUID>?
    /// Songs taken out to play now, which come back if that fails. Forgotten on `reset`, so a
    /// failure that comes later doesn't put an earlier account's song in the next one's list.
    @ObservationIgnored private var taken: Set<UUID> = []
    private var awaitingAccount: Bool { heldBeforeSignIn != nil }
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    private let logger = Logger(subsystem: "lyrics.app", category: "UpNext")

    nonisolated static let defaultsKey = "upNext.songs"
    nonisolated static let accountKey = "upNext.account"
    nonisolated static let signInKey = "upNext.heldBeforeSignIn"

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
        accountID = defaults?.string(forKey: Self.accountKey)
        if let pending = defaults?.stringArray(forKey: Self.signInKey) {
            heldBeforeSignIn = Set(pending.compactMap(UUID.init(uuidString:)))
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

    /// Whether the player should keep polling for the list: songs are held, waiting for the
    /// playing song to end, or for one to play at all (only a poll can tell). Not once Spotify
    /// has said queueing needs Premium, as none of them can go.
    var needsPlayer: Bool {
        !songs.isEmpty && !premiumRequired
    }

    /// Whether hand-offs wait to learn whose account signed in.
    var isAwaitingAccount: Bool { awaitingAccount }

    // MARK: Editing the list

    /// Takes `track` into the list, when a song is loaded in Spotify or songs are already held
    /// (it goes behind them). Returns `false` otherwise, as there's no song ending to hand it
    /// over before, when Spotify wants Premium for queueing, and for a local file, which
    /// Spotify's queue won't take: the caller sends it to Spotify, which says so at once.
    func hold(_ track: Track) -> Bool {
        guard !premiumRequired, LikedTracks.canSave(track.playURI) else { return false }
        guard player.track != nil || !songs.isEmpty else { return false }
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
        // The drop target can leave the list during a drag. Only an explicit end
        // drop moves the songs to the bottom.
        let index: Int
        if let target {
            guard let position = rest.firstIndex(where: { $0.id == target }) else { return }
            index = position
        } else {
            index = rest.endIndex
        }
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

    /// Takes a song out of the list to play it now. Returns it with where it was, so it can be
    /// put back if playing it fails.
    func take(_ id: UUID) -> (song: QueuedSong, index: Int)? {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return nil }
        let song = songs.remove(at: index)
        taken.insert(id)
        songsChanged()
        return (song, index)
    }

    /// The tap removes the song synchronously. Restore it only when the request
    /// definitely didn't start playback. Requeueing a lost reply can play it twice.
    func playTaken(_ item: (song: QueuedSong, index: Int), context: PlaybackContext?, with service: PlayService) async {
        guard taken.contains(item.song.id), !awaitingAccount else {
            putBack(item.song, at: item.index)
            return
        }
        let playback = QueuePlayback.forQueued(item.song.track, context: context)
        switch await service.playQueued(playback) {
        case .refused, .dropped:
            putBack(item.song, at: item.index)
        case .accepted, .unknown:
            taken.remove(item.song.id)
        }
    }

    /// Puts a song `take` took back where it was, or as near as the list now allows.
    func putBack(_ song: QueuedSong, at index: Int) {
        guard taken.remove(song.id) != nil, !songs.contains(where: { $0.id == song.id }) else { return }
        songs.insert(song, at: min(max(0, index), songs.count))
        songsChanged()
    }

    /// Forgets everything, as after logging out: the next account starts with an empty list.
    func reset() {
        handOffTask?.cancel()
        handOffTask = nil
        generation += 1
        songs = []
        taken = []
        spotifyQueue = []
        handedOff = nil
        retryAt = nil
        reportedFailure = nil
        premiumRequired = false
        setHeldBeforeSignIn(nil)
        player = UpNextPlayerState()
        setAccount(nil)
        songsChanged()
    }

    /// Someone signed in (again): holds hand-offs until `signedIn(as:)` says whose account it is.
    func accountMayHaveChanged() {
        // A song on its way, or taken out to play, counts too: if it fails, it comes back to the
        // list. After two sign-ins in a row, what was held between them was neither's, so it's
        // counted too.
        var earlier = heldBeforeSignIn ?? []
        earlier.formUnion(songs.map(\.id))
        earlier.formUnion(taken)
        if let handedOff { earlier.insert(handedOff.song.id) }
        setHeldBeforeSignIn(earlier)
        premiumRequired = false
        onNeedsPlayerChanged?(needsPlayer)
    }

    /// The signed-in account, or `nil` when Spotify won't say. The list is kept for the account
    /// it was made with; for another, its songs go, and any queued since signing in stay, as
    /// they're the new account's. While Spotify won't say, a list made with a known account
    /// keeps waiting (it may be someone else signing in), and the caller asks again; a list
    /// whose account was never known goes ahead.
    func signedIn(as id: String?) {
        guard let id else {
            if accountID == nil {
                setHeldBeforeSignIn(nil)
                evaluate()
            }
            return
        }
        if let accountID, accountID != id {
            let earlier = heldBeforeSignIn
            let since = earlier.map { earlier in songs.filter { !earlier.contains($0.id) } } ?? []
            reset()
            if !since.isEmpty {
                songs = since
                songsChanged()
            }
        } else {
            setHeldBeforeSignIn(nil)
        }
        setAccount(id)
        evaluate()
    }

    private func setHeldBeforeSignIn(_ ids: Set<UUID>?) {
        heldBeforeSignIn = ids
        if let ids {
            defaults?.set(ids.map(\.uuidString).sorted(), forKey: Self.signInKey)
        } else {
            defaults?.removeObject(forKey: Self.signInKey)
        }
    }

    private func setAccount(_ id: String?) {
        guard accountID != id else { return }
        accountID = id
        defaults?.set(id, forKey: Self.accountKey)
    }

    private func songsChanged() {
        if let data = try? JSONEncoder().encode(songs) {
            defaults?.set(data, forKey: Self.defaultsKey)
        }
        onNeedsPlayerChanged?(needsPlayer)
    }

    // MARK: Following the player

    /// Takes the player's latest state, and hands the top song over if it's time. Returns the
    /// hand-off when one started.
    @discardableResult
    func update(_ state: UpNextPlayerState) -> Task<Bool, Never>? {
        let previous = player
        player = state
        // Copies listed before may have played or gone since.
        if state.track?.id != previous.track?.id { spotifyQueue = [] }
        var needsQueueCheck = false
        if let handedOff, let track = state.track {
            let isHandedOff = track.playURI == handedOff.song.uri || track.id == handedOff.song.trackID
            if isHandedOff, track.id != handedOff.during {
                // It's playing: the next may go when this one nears its end.
                self.handedOff = nil
            } else if track.id != previous.track?.id {
                // Another song started first: one queued in Spotify itself, or it was skipped
                // there. Still in Spotify's queue, it stays the one to wait for. A skip that was
                // to land on it landed here instead, so the next skip lands on it.
                self.handedOff?.isSkippedTo = false
                needsQueueCheck = true
            } else if Self.startedOver(from: previous, to: state) {
                // The same song from the top: the one handed over, if it was this song again,
                // or a repeat or a seek.
                if isDemo {
                    // The demo's song starting over stands in for the next one playing.
                    self.handedOff = nil
                } else {
                    needsQueueCheck = true
                }
            }
        }
        if !previous.isFollowing, state.isFollowing {
            // It may have played while the app was suspended.
            needsQueueCheck = true
        }
        if needsQueueCheck, handedOff != nil {
            onNeedsQueueCheck?()
        }
        return evaluate()
    }

    /// Whether the song went back to its start (it ended and played again, or was sought).
    nonisolated static func startedOver(from previous: UpNextPlayerState, to state: UpNextPlayerState) -> Bool {
        guard previous.track?.id == state.track?.id else { return false }
        return state.progressMs < 15_000 && previous.progressMs - state.progressMs > 5_000
    }

    /// Spotify's queue as fetched, asked for at `date`. A handed-off song missing from it was
    /// played while the app wasn't looking, or taken out in Spotify, so waiting for it would
    /// hold the rest back.
    func spotifyQueueLoaded(_ tracks: [Track], at date: Date) {
        // The demo's made-up queue never lists its songs; its song starting over stands in.
        guard !isDemo else { return }
        spotifyQueue = tracks.map(\.playURI)
        // While it's on its way, Spotify may not have it yet.
        guard handOffTask == nil, let handedOff, date.timeIntervalSince(handedOff.at) >= Self.settleTime else { return }
        guard !tracks.contains(where: { $0.playURI == handedOff.song.uri }) else { return }
        self.handedOff = nil
        evaluate()
    }

    /// Spotify's recently played songs, newest first. A handed-off song still listed in Spotify's
    /// queue (as a later song of the album or playlist playing, say) may still have played while
    /// the app wasn't looking: if it's there since the hand-off, the next may go. Only once
    /// another song plays, as the one it was handed over during, or the song itself, say nothing.
    func recentlyPlayedLoaded(_ history: [PlayHistoryItem]) {
        guard !isDemo, handOffTask == nil, let handedOff, let track = player.track else { return }
        guard track.id != handedOff.during, track.playURI != handedOff.song.uri else { return }
        // Queued again while it played: that play ended after the hand-off, so the history
        // can't tell the two apart. Seeing it start over, or gone from the queue, will.
        guard handedOff.song.trackID != handedOff.during else { return }
        guard Self.played(handedOff.song.uri, since: handedOff.at, in: history) else { return }
        self.handedOff = nil
        evaluate()
    }

    /// Whether `history` has `uri` played at or after `date`.
    nonisolated static func played(_ uri: String, since date: Date, in history: [PlayHistoryItem]) -> Bool {
        history.contains { item in
            guard item.track.playURI == uri, let playedAt = item.playedAt else { return false }
            return playedAt >= date
        }
    }

    /// Asks Spotify what played lately, for a handed-off song that may have played unseen.
    func checkRecentlyPlayed() async {
        guard !isDemo, handOffTask == nil, handedOff != nil else { return }
        guard let history = try? await api.recentlyPlayed(limit: 20) else { return }
        recentlyPlayedLoaded(history)
    }

    /// Hands every held song to Spotify now, in order, before something the list can't hold (a
    /// podcast episode) goes to the end of Spotify's queue, so that doesn't play ahead of songs
    /// queued before it. Returns whether all of them went; one that's put back to try again
    /// later (offline, say) stops the rest.
    @discardableResult
    func handOffAll() async -> Bool {
        while true {
            // One request at a time, so Spotify gets the songs in order.
            while let handOffTask { _ = await handOffTask.value }
            guard let top = songs.first else { return true }
            guard player.canQueue, !awaitingAccount, !premiumRequired else { return false }
            retryAt = nil
            let went = await handOff(isSkippedTo: false).value
            if !went, songs.first?.id == top.id { return false }
        }
    }

    /// Before the app's Next button skips: makes sure the skip lands on the top song, handing
    /// it over now unless one handed over already waits for this skip. Returns whether Spotify
    /// just took a song, so the caller can give it a moment before skipping.
    func handOffBeforeSkipping() async -> Bool {
        // One request at a time, so Spotify gets the songs in order.
        var justSent = false
        while let handOffTask {
            justSent = await handOffTask.value || justSent
        }
        guard !awaitingAccount, !premiumRequired else { return false }
        if var handedOff, !handedOff.isSkippedTo {
            // Handed over as the song nears its end; this skip plays it.
            handedOff.isSkippedTo = true
            self.handedOff = handedOff
            return justSent
        }
        // Nothing handed over, or a skip already lands on it and this one moves past it.
        guard !songs.isEmpty, player.canQueue else { return justSent }
        retryAt = nil
        return await handOff(isSkippedTo: true).value || justSent
    }

    /// As the Mac app quits: gives Spotify the top song, so at least that one still plays, as when
    /// the iPhone app leaves the screen. Waits at most `limit`; a song that hasn't gone by then is
    /// back in the saved list, at the risk of playing twice, rather than lost.
    func handOffBeforeQuitting(within limit: Duration = .seconds(2)) async {
        guard needsHandOffBeforeQuitting else { return }
        let task = handOffTask ?? handOff(isSkippedTo: false)
        let song = handedOff?.song
        let timeout = Task {
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, handOffTask != nil, let song, !songs.contains(where: { $0.id == song.id }) else { return }
            songs.insert(song, at: 0)
            songsChanged()
        }
        // Whichever comes first.
        await withCheckedContinuation { continuation in
            var isDone = false
            let finish: @MainActor () -> Void = {
                guard !isDone else { return }
                isDone = true
                continuation.resume()
            }
            Task { _ = await task.value; timeout.cancel(); finish() }
            Task { await timeout.value; finish() }
        }
    }

    /// Whether quitting now would leave a held song that could still go to Spotify: none waits
    /// there already, or one is on its way.
    var needsHandOffBeforeQuitting: Bool {
        guard !isDemo else { return false }
        if handOffTask != nil { return true }
        return handedOff == nil && !songs.isEmpty && player.canQueue && !awaitingAccount && !premiumRequired
    }

    /// Whether the top song should go to Spotify now.
    nonisolated static func isTimeToHandOff(_ state: UpNextPlayerState, now: Date, retryAt: Date?) -> Bool {
        if let retryAt, now < retryAt { return false }
        // An episode's end can't be seen coming, so the song waits in Spotify's queue. Only the
        // one: the rest can still be moved, and go one at a time once it plays.
        if state.isPlayingEpisode { return true }
        // With nothing loaded there's no song ending, and Spotify would queue it nowhere.
        guard state.track != nil, let remaining = state.remainingMs else { return false }
        // Leaving: the app may not get to do it later.
        if !state.isFollowing { return true }
        return state.isPlaying && remaining <= handOffLeadMs
    }

    @discardableResult
    private func evaluate() -> Task<Bool, Never>? {
        guard handedOff == nil, handOffTask == nil, !awaitingAccount, !premiumRequired, !songs.isEmpty else { return nil }
        guard Self.isTimeToHandOff(player, now: now(), retryAt: retryAt) else { return nil }
        return handOff(isSkippedTo: false)
    }

    /// Gives Spotify the top song.
    private func handOff(isSkippedTo: Bool) -> Task<Bool, Never> {
        let song = songs.removeFirst()
        songsChanged()
        let earlier = handedOff
        handedOff = HandOff(song: song, at: now(), during: player.track?.id, isSkippedTo: isSkippedTo)
        let generation = generation
        let signIn = SpotifyAuthService.shared.currentSignIn
        let task = Task { [weak self, api, isDemo] () -> Bool in
            let failure: Error?
            if isDemo {
                // The demo has no Spotify to tell.
                failure = nil
            } else {
                let work = BackgroundWork.begin("Give Spotify the next song")
                do {
                    try Task.checkCancellation()
                    try await SpotifyAPI.$expectedSignIn.withValue(signIn) {
                        try await api.addToQueue(uri: song.uri)
                    }
                    failure = nil
                } catch {
                    // A dropped reply may hide a successful POST. Check the queue
                    // before returning the song to the list for another attempt.
                    if !error.isCancellation, !SpotifyPlayerService.wasNotCarriedOut(error),
                       self?.generation == generation, self?.awaitingAccount == false,
                       self?.handedOff?.song.id == song.id, signIn == SpotifyAuthService.shared.currentSignIn,
                       let queue = try? await api.queue().queue, self?.showsHandOff(of: song.uri, in: queue) == true {
                        failure = nil
                    } else {
                        failure = error
                    }
                }
                work.end()
            }
            guard let self else { return failure == nil }
            return self.finishHandOff(of: song, after: earlier, generation: generation, failure: failure)
        }
        handOffTask = task
        return task
    }

    /// Whether `queue`, fetched after a hand-off whose answer was lost, shows Spotify took the
    /// song: it's next, and not just because a copy of it was there already.
    private func showsHandOff(of uri: String, in queue: [Track]) -> Bool {
        queue.first?.playURI == uri
            && queue.filter { $0.playURI == uri }.count > spotifyQueue.filter { $0 == uri }.count
    }

    /// `earlier` is the song handed over before this one and still waited for, if any.
    private func finishHandOff(of song: QueuedSong, after earlier: HandOff?, generation: Int, failure: Error?) -> Bool {
        // Reset while it was on its way: that cleared the list, and maybe started another.
        guard generation == self.generation else { return failure == nil }
        handOffTask = nil
        // Seen playing while the request was on its way, so Spotify did take it and only the
        // answer was lost. Back in the list, it would play a second time. (Refused, it was
        // another copy that played.)
        let hasPlayed = handedOff?.song.id != song.id
            && failure.map { !SpotifyPlayerService.wasNotCarriedOut($0) } ?? false
        guard let failure, !hasPlayed else {
            handOffCount += 1
            retryAt = nil
            reportedFailure = nil
            if premiumRequired {
                premiumRequired = false
                onNeedsPlayerChanged?(needsPlayer)
            }
            if songs.contains(where: { $0.id == song.id }) {
                // Put back as the app was quitting (`handOffBeforeQuitting`), but it made it.
                remove(song.id)
            }
            // Spotify's queue lists it from about now.
            if handedOff?.song.id == song.id {
                handedOff?.at = now()
            } else if hasPlayed {
                evaluate()
            }
            return true
        }
        if handedOff?.song.id == song.id {
            // One handed over before it (as when handing them all over) still waits in
            // Spotify's queue.
            handedOff = earlier
        }
        logger.error("Hand-off failed: \(failure.localizedDescription, privacy: .public)")
        if case SpotifyAPIError.premiumRequired = failure, !awaitingAccount {
            premiumRequired = true
        }
        switch Self.retryDelay(after: failure) {
        case .some(let delay):
            // Back on top, to go again later, if quitting hasn't put it back already.
            if !songs.contains(where: { $0.id == song.id }) {
                songs.insert(song, at: 0)
            }
            songsChanged()
            retryAt = now().addingTimeInterval(delay)
            // Someone signed in again while it was on its way: nothing went wrong.
            if reportedFailure != song.id, !failure.isCancellation, !awaitingAccount {
                reportedFailure = song.id
                report("Couldn't give Spotify your next song. \(failure.localizedDescription)")
            }
        case .none:
            // Spotify won't take this one (it doesn't know the song, say); the rest can still go.
            guard !awaitingAccount else { return false }
            report("Spotify couldn't queue \u{201C}\(song.name)\u{201D}. \(failure.localizedDescription)")
            evaluate()
        }
        return false
    }

    /// How long to wait before handing the song over again after `error`, or `nil` when
    /// Spotify refused this song itself and trying again won't help: a 400, a URI it can't
    /// queue. Other refusals (a 403 "Restriction violated", a 404 for the device) are about the
    /// player, not the song, and would refuse every song after it the same way.
    nonisolated static func retryDelay(after error: Error) -> TimeInterval? {
        guard let error = error as? SpotifyAPIError else {
            // Offline, or the request was interrupted.
            return 10
        }
        switch error {
        case .rateLimited(let seconds):
            return TimeInterval(max(1, seconds))
        case .server(400, _):
            return nil
        case .premiumRequired:
            return 60
        case .noActiveDevice, .unauthorized, .badResponse, .server:
            return 15
        }
    }

    // MARK: Wiring

    /// Follows `player`, and `queue`'s fetches, from app launch.
    func follow(_ player: some UpNextPlayer, queue: PlayerQueue) {
        // A poll sets the song, its position and whether it plays one after another; waiting
        // a moment sees them together, not a new song with the old position. On the main
        // queue, which keeps running while a drag or scroll holds the run loop.
        // A poll that finds everything as expected changes nothing, but moves the song on.
        player.objectWillChange
            .merge(with: player.polled)
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.update(UpNextPlayerState(
                    track: player.track,
                    isPlayingEpisode: player.isPlayingEpisode,
                    isPlaying: player.isPlaying,
                    // Polls only reset the position when it drifts, so it's counted on here.
                    progressMs: player.interpolatedProgressMs,
                    isFollowing: player.isLive
                ))
            }
            .store(in: &cancellables)
        queue.onLoad = { [weak self] tracks, date in
            self?.spotifyQueueLoaded(tracks, at: date)
        }
        onNeedsQueueCheck = { [weak self, weak player, weak queue] in
            guard let player, let queue else { return }
            Task {
                _ = try? await queue.upcoming(after: player.track?.id, maxAge: 0)
                // Still waiting: the song may be listed again later in the album or playlist.
                await self?.checkRecentlyPlayed()
            }
        }
        onNeedsPlayerChanged = { [weak player] needed in
            player?.keepsPollingForUpNext = needed
        }
        player.keepsPollingForUpNext = needsPlayer
    }
}

/// What a queue shows after the song playing: Spotify's queue with the app's held songs where
/// they'll play. A song handed to Spotify plays after anything queued in Spotify before it, and
/// the held ones follow it; with none handed over, they come first. (Songs queued in the Spotify
/// app would play before them, but the Web API lists them with the album or playlist's own
/// songs, so they show after them too.)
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

        /// Match the actual first copy. A later occurrence of the same song is a different tap.
        func isNextHandOff(_ handOff: UpNext.HandOff?, first: Track?) -> Bool {
            guard let handOff, !handOff.isSkippedTo, first?.playURI == handOff.song.uri else { return false }
            switch self {
            case .spotify(let song, position: 0): return song.playURI == handOff.song.uri
            case .sent(let song): return song.id == handOff.song.id
            default: return false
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

        /// The songs whose Like or Liked the rows show, in row order, once each: songs Spotify
        /// has (not local files).
        var likeCheckURIs: [String] {
            var seen = Set<String>()
            return rows.map(\.track.playURI).filter { LikedTracks.canSave($0) && seen.insert($0).inserted }
        }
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
/// When the time runs out first, iOS suspends the app and the request ends when it's back.
@MainActor
final class BackgroundWork {
    #if canImport(UIKit)
    private var id: UIBackgroundTaskIdentifier = .invalid

    static func begin(_ name: String) -> BackgroundWork {
        let work = BackgroundWork()
        work.id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak work] in
            work?.end()
        }
        return work
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
    #else
    static func begin(_ name: String) -> BackgroundWork { BackgroundWork() }
    func end() {}
    #endif
}
