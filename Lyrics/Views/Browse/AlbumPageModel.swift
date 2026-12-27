import Foundation

/// What the album page shows: the album, all its tracks (the first page comes with the album,
/// the rest load right after, one page at a time), and what Play, Shuffle and a tap on a track
/// do.
@MainActor
final class AlbumPageModel: ObservableObject {
    let id: String

    @Published private(set) var state = LoadState<Void>.idle
    @Published private(set) var album: SimplifiedAlbum?
    /// In album order, with `album` filled in.
    @Published private(set) var tracks: [Track] = []
    /// Every page of tracks has loaded, so the total time is known.
    @Published private(set) var hasAllTracks = false
    /// Additional pages of tracks are currently being fetched.
    @Published private(set) var isLoadingMoreTracks = false
    /// Fetching a later track page failed (non-cancellation), so the user can retry it.
    @Published private(set) var canRetryMoreTracks = false

    private let api: SpotifyAPI
    private let playService: PlayService

    /// Albums with more pages than this stop loading there; no real album gets close.
    static let maxTrackPages = 20

    /// Bumped by `load`, so an earlier load still paging through tracks stops adding them.
    private var generation = 0
    /// Where paging through the tracks stopped when the page went away: the last page loaded
    /// and how many pages that makes. The next `loadIfNeeded` goes on from there.
    private var interruptedPaging: (page: Page<Track>, pages: Int)?
    /// Where paging failed with a non-cancellation error, so "Try Again" resumes from there.
    private var failedPaging: (page: Page<Track>, pages: Int)?
    /// The last page of the tracks shown, to go on from if a refresh fails.
    private var lastPaging: (page: Page<Track>, pages: Int)?
    private let isDemo: Bool

    init(id: String, api: SpotifyAPI = .shared, playService: PlayService? = nil, isDemo: Bool? = nil) {
        self.id = id
        self.api = api
        self.playService = playService ?? .shared
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
    }

    func loadIfNeeded() async {
        switch state {
        case .idle, .loading:
            // While it's loading too: whoever asked first may have left the page, and their load
            // ends with them.
            await load()
        default:
            // A new visit can start before the previous visit's cancelled page returns.
            // Resume from the last page that actually made it onto the screen.
            if let interrupted = interruptedPaging ?? (isLoadingMoreTracks ? unfinishedPaging : nil), let album {
                generation += 1
                interruptedPaging = nil
                await loadRemainingTracks(after: interrupted.page, pages: interrupted.pages, album: album, generation: generation)
            }
        }
    }

    func load() async {
        generation += 1
        let generation = generation
        interruptedPaging = nil
        failedPaging = nil
        canRetryMoreTracks = false
        isLoadingMoreTracks = false
        if album == nil { state = .loading }
        do {
            let full = try await fetchAlbum()
            guard generation == self.generation else { return }
            album = full.album
            tracks = full.tracksWithAlbum
            hasAllTracks = !full.tracks.hasMore
            lastPaging = (full.tracks, 1)
            state = .loaded(())
            await loadRemainingTracks(after: full.tracks, pages: 1, album: full.album, generation: generation)
        } catch {
            guard generation == self.generation else { return }
            if error.isCancellation {
                // The page went away before the album came. That isn't a failure: the next
                // `loadIfNeeded` starts over.
                if album == nil { state = .idle } else { interruptedPaging = unfinishedPaging }
            } else if album == nil {
                state = .failed(error.localizedDescription)
            } else if let unfinishedPaging {
                // The album stays as it was, with the way to its missing tracks.
                failedPaging = unfinishedPaging
                canRetryMoreTracks = true
            }
        }
    }

    /// Where the tracks shown stop, when some are missing.
    private var unfinishedPaging: (page: Page<Track>, pages: Int)? {
        guard !hasAllTracks, let lastPaging, lastPaging.page.hasMore, lastPaging.pages < Self.maxTrackPages else { return nil }
        return lastPaging
    }

    private func fetchAlbum() async throws -> FullAlbum {
        #if DEBUG
        if isDemo {
            guard let album = LibraryDemo.album(id: id) else { throw SpotifyAPIError.server(404, "Not in the demo") }
            return album
        }
        #endif
        return try await api.album(id: id)
    }

    func retryRemainingTracks() async {
        guard let failed = failedPaging, let album, !isLoadingMoreTracks else { return }
        failedPaging = nil
        await loadRemainingTracks(after: failed.page, pages: failed.pages, album: album, generation: generation)
    }

    /// Pages through the rest of the tracks. A failure leaves the tracks loaded so far, and
    /// the total time unknown; an interruption is picked up by the next `loadIfNeeded`.
    private func loadRemainingTracks(after first: Page<Track>, pages loaded: Int, album: SimplifiedAlbum, generation: Int) async {
        guard first.hasMore, loaded < Self.maxTrackPages else {
            hasAllTracks = !first.hasMore
            return
        }
        isLoadingMoreTracks = true
        canRetryMoreTracks = false
        defer {
            if generation == self.generation {
                isLoadingMoreTracks = false
            }
        }
        var page = first
        var pages = loaded
        while page.hasMore, pages < Self.maxTrackPages {
            let next: Page<Track>
            do {
                guard let response = try await api.nextPage(after: page) else { throw SpotifyAPIError.badResponse }
                next = response
            } catch {
                if generation == self.generation {
                    if error.isCancellation {
                        interruptedPaging = (page, pages)
                    } else {
                        failedPaging = (page, pages)
                        canRetryMoreTracks = true
                    }
                }
                return
            }
            // A pull to refresh started over meanwhile; its own paging fills the list.
            guard generation == self.generation else { return }
            tracks += next.items.map { $0.inAlbum(album) }
            page = next
            pages += 1
            lastPaging = (page, pages)
        }
        hasAllTracks = !page.hasMore
    }

    // MARK: Playing

    // These two don't wait for the songs.
    func play() async { await playService.play(contextURI: "spotify:album:\(id)") }

    func shuffle() async { await playService.shuffle(contextURI: "spotify:album:\(id)") }

    /// Plays the album from the track at `index` in `tracks`, so the rest of the album follows.
    func play(trackAt index: Int) async {
        guard let album, tracks.indices.contains(index) else { return }
        await playService.play(contextURI: album.uri, offset: .position(index))
    }

    // MARK: Display

    /// The tracks of one disc, with each one's index in `tracks`.
    struct Disc: Identifiable, Equatable {
        let number: Int
        let tracks: [IndexedTrack]
        var id: Int { number }
    }

    struct IndexedTrack: Identifiable, Equatable {
        let index: Int
        let track: Track
        var id: Int { index }
        /// The number shown in the row: Spotify's track number on its disc.
        var number: Int { track.trackNumber ?? index + 1 }
    }

    /// Tracks grouped by disc, in disc order.
    var discs: [Disc] {
        let indexed = tracks.enumerated().map { IndexedTrack(index: $0.offset, track: $0.element) }
        let grouped = Dictionary(grouping: indexed) { $0.track.discNumber ?? 1 }
        return grouped.keys.sorted().map { Disc(number: $0, tracks: grouped[$0]!) }
    }

    /// Disc headers only make sense when there's more than one disc.
    var showsDiscHeaders: Bool { discs.count > 1 }

    /// The small print beside the cover: "2024", "12 songs".
    func notes(of album: SimplifiedAlbum) -> [String] {
        // An album is what one expects; a single or a compilation says so.
        let kind = album.albumType.flatMap { $0.isEmpty || $0.lowercased() == "album" ? nil : $0.capitalized }
        return [kind, album.releaseYear, countText(of: album)].compactMap(\.self).filter { !$0.isEmpty }
    }

    func countText(of album: SimplifiedAlbum) -> String {
        let count = album.totalTracks ?? tracks.count
        return count == 1 ? "1 song" : "\(count) songs"
    }

    /// "48 min", once every track has loaded.
    var lengthText: String? {
        guard hasAllTracks, !tracks.isEmpty else { return nil }
        return Self.formatTotal(ms: tracks.reduce(0) { $0 + $1.durationMs })
    }

    /// The full release date, such as "May 17, 2024", as precise as Spotify says.
    var releaseDateText: String? {
        guard let album, let date = album.releaseDate, !date.isEmpty else { return nil }
        return AlbumReleaseDate.text(date, precision: album.releaseDatePrecision)
    }

    /// "48 min", or "1 hr 12 min".
    static func formatTotal(ms: Int) -> String {
        let minutes = Int((Double(ms) / 60_000).rounded())
        if minutes >= 60 {
            let rest = minutes % 60
            return rest == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(rest) min"
        }
        return "\(max(minutes, ms > 0 ? 1 : 0)) min"
    }
}
