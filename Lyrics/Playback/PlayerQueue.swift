import Foundation
import Observation

/// Spotify's queue (`GET /me/player/queue`), fetched in one place for both the queue sheet and
/// the coordinator, which reads the next song early to get its lyrics ready. An answer is
/// reused while it's fresh enough for the asker and still belongs to the playing song, and
/// callers asking at the same time share one request.
@MainActor
@Observable
final class PlayerQueue {
    static let shared = PlayerQueue()

    /// Songs coming up next, in order. Podcast episodes are left out, as `Track` can't hold them.
    private(set) var upNext: [Track] = []
    /// What Next plays; `nil` when that isn't a song.
    var next: Track? { startsWithOther ? nil : upNext.first }
    private var startsWithOther = false
    /// The playing song's id when `upNext` was fetched; `nil` before the first fetch.
    private(set) var loadedFor: String?
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    /// Goes up on each `reset`, so an open queue knows to load again.
    private(set) var resetCount = 0
    /// Goes up when shuffle or what's playing from changed, so an open queue loads the new order.
    private(set) var orderCount = 0

    /// Runs after each fetch with what it found and when it was asked for, so `UpNext` can tell
    /// whether a song it handed to Spotify has played.
    @ObservationIgnored var onLoad: (@MainActor ([Track], Date) -> Void)?

    private let api: SpotifyAPI
    private let now: () -> Date
    private var fetchedAt = Date.distantPast
    private var generation = 0
    private var inFlight: (trackID: String?, task: Task<QueueResponse, Error>)?

    init(api: SpotifyAPI = .shared, now: @escaping () -> Date = Date.init) {
        self.api = api
        self.now = now
    }

    /// The queue as of at most `maxAge` seconds ago, while `trackID` is playing.
    func upcoming(after trackID: String?, maxAge: TimeInterval) async throws -> [Track] {
        if hasLoaded, loadedFor == trackID, now().timeIntervalSince(fetchedAt) < maxAge {
            return upNext
        }
        if let inFlight {
            if inFlight.trackID == trackID {
                let generation = self.generation
                let answer = try await inFlight.task.value
                guard generation == self.generation else { throw CancellationError() }
                return answer.queue
            }
            // The playing song changed while an earlier queue fetch was in flight; replace it.
            inFlight.task.cancel()
        }
        #if DEBUG
        // The demo has no Spotify to ask, so it shows a made-up queue.
        let demo = DemoSong.isActive
        #else
        let demo = false
        #endif
        generation += 1
        let generation = self.generation
        let askedAt = now()
        let task = Task { [api] in demo ? QueueResponse(queue: Self.demoQueue) : try await api.queue() }
        inFlight = (trackID, task)
        isLoading = true
        defer {
            if generation == self.generation {
                inFlight = nil
                isLoading = false
            }
        }
        let answer = try await task.value
        guard generation == self.generation else { throw CancellationError() }
        let tracks = answer.queue
        upNext = tracks
        startsWithOther = answer.startsWithOther
        loadedFor = trackID
        fetchedAt = now()
        hasLoaded = true
        onLoad?(tracks, askedAt)
        return tracks
    }

    /// What `-DemoSong` shows as coming up next.
    nonisolated static let demoQueue: [Track] = [
        ("Harbor Lights", "Lyrics Demo", 214_000),
        ("Paper Planes at Dawn", "The Example Band", 187_000),
        ("Slow Rain", "Lyrics Demo", 245_000),
        ("Neon Avenue", "Placeholder & Friends", 198_000)
    ].enumerated().map { index, song in
        Track(
            id: "DemoQueue\(index)",
            name: song.0,
            durationMs: song.2,
            artists: [Artist(name: song.1)],
            album: Album(name: "Demo", images: [])
        )
    }

    /// The next fetch goes to Spotify, after playback changed here. An answer already on its way
    /// is from before that, so it's dropped, and an open queue waiting for it loads again.
    func invalidate() {
        fetchedAt = .distantPast
        if inFlight != nil { orderChanged() }
    }

    /// Shuffle was turned on or off, or another album or playlist started: what's next changed,
    /// also in an answer already on its way.
    func orderChanged() {
        orderCount += 1
        fetchedAt = .distantPast
        guard let inFlight else { return }
        generation += 1
        inFlight.task.cancel()
        self.inFlight = nil
        isLoading = false
    }

    /// Forgets everything, as after logging out.
    func reset() {
        generation += 1
        resetCount += 1
        inFlight?.task.cancel()
        inFlight = nil
        upNext = []
        startsWithOther = false
        loadedFor = nil
        hasLoaded = false
        isLoading = false
        fetchedAt = .distantPast
    }
}

/// How tapping a song in the queue plays it. Spotify has no "jump to this queue item" call,
/// and skipping forward until it plays would send a request per song, so the song is played
/// in the context it's queued from where that can be told, and on its own otherwise.
enum QueuePlayback: Equatable {
    /// Play `contextURI` starting at `trackURI`, so the rest of the album or playlist follows.
    case context(String, startingAt: String)
    /// Play just this song.
    case track(String)

    static func forQueued(_ track: Track, context: PlaybackContext?) -> QueuePlayback {
        let uri = track.playURI
        guard let context, context.acceptsTrackOffset, !uri.hasPrefix("spotify:local:") else {
            return .track(uri)
        }
        if context.type == "album" {
            // Songs added to the queue by hand come from other albums; they'd fail to start here.
            guard let albumURI = track.album.uri, albumURI == context.uri else { return .track(uri) }
        }
        // A playlist's songs aren't known here without fetching the playlist; Spotify answers
        // with an error when the song isn't in it, and `play` then plays the song on its own.
        return .context(context.uri, startingAt: uri)
    }

    /// Starts the song through `service`. Only a definite context refusal is retried.
    @MainActor
    @discardableResult
    func play(with service: PlayService) async -> Bool {
        await service.playQueued(self) == .accepted
    }

    /// A lost reply can mean playback already started. Retrying would restart the song.
    static func shouldFallBack(after error: Error) -> Bool {
        guard case SpotifyAPIError.server(let status, _) = error else { return false }
        return status == 400 || status == 404
    }
}
