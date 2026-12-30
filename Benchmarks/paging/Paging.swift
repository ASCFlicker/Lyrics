import Foundation

// Offline dependencies for the production loaders and catalog models. No URLSession or decoding.
final class SpotifyAPI {
    static let shared = SpotifyAPI()
    @TaskLocal static var expectedSignIn: Int?
    var results: [Int: SearchResults] = [:]
    func get(_ path: String, query: [URLQueryItem]) async throws -> SearchResults? {
        let offset = Int(query.first { $0.name == "offset" }!.value!)!
        return results[offset]!
    }
    func nextPage<T>(after page: Page<T>) async throws -> Page<T>? { fatalError() }
}
enum SpotifyAPIError: Error { case badResponse }
struct SpotifyAuthService {
    static let shared = Self()
    let currentSignIn: Int? = nil
}
enum AppRoute { case artist(id: String), album(id: String), playlist(id: String) }
struct PlayService {
    enum Offset { case uri(String) }
    func play(contextURI: String, offset: Offset? = nil) async { fatalError() }
    func play(trackURIs: [String]) async { fatalError() }
}
enum LoadState<T> {
    case idle, loading, loaded(T), failed(String)
    var value: T? { if case .loaded(let value) = self { return value }; return nil }
    var isLoading: Bool { if case .loading = self { return true }; return false }
}

@main @MainActor
struct Paging {
    struct Stamp {
        let wall = DispatchTime.now().uptimeNanoseconds
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    }

    static func main() async {
        for count in [5, 20, 200] { await measure(pages: count, library: true) }
        for count in [5, 100] { await measure(pages: count, library: false) }
    }

    static func measure(pages: Int, library: Bool) async {
        let width = library ? 50 : 10
        let api = SpotifyAPI()
        var tracks: [Page<Track>] = []
        var expected: [String] = []
        for p in 0..<pages {
            let offset = p * width
            let more = p + 1 < pages
            // Overlap one row with the preceding page, retaining server offsets.
            let rows = (0..<width).map { i in
                let id = String(format: "%022d", p * (width - 1) + i)
                if p == 0 || i > 0 { expected.append(id) }
                return Track(id: id, name: "Song \(id)", durationMs: 180000,
                             artists: [Artist(name: "Artist")], album: Album(name: "Album", images: []),
                             uri: "spotify:track:\(id)")
            }
            tracks.append(Page(items: rows, next: more ? String(p + 1) : nil, offset: offset))
            let page = SearchPage(items: rows.map(SearchItem.track), offset: offset, limit: width,
                                  total: pages * width, hasMore: more)
            api.results[offset] = SearchResults(pages: [.track: page])
        }
        let uris = expected.map { "spotify:track:\($0)" }
        var wall: [UInt64] = []
        var cpu: [UInt64] = []
        // Discard the warm-up. Time construction and loading, then check every run.
        for run in 0...11 {
            let start = Stamp()
            let end: Stamp
            if library {
                let pager = LibraryPager<Track>(api: api, itemID: \.id, firstPage: { _ in tracks[0] },
                                                nextPage: { _, page in tracks[Int(page.next!)!] })
                await pager.loadAll(upTo: .max)
                end = Stamp()
                precondition(!pager.hasMore && pager.items.map(\.id) == expected)
            } else {
                let loader = SearchCategoryLoader(query: "song", type: .track,
                                                  firstPage: api.results[0]![.track], api: api)
                for _ in 1..<pages { await loader.loadMore() }
                end = Stamp()
                precondition(!loader.hasMore && loader.items.map(\.id) == uris)
            }
            if run > 0 {
                wall.append(end.wall - start.wall)
                cpu.append(end.cpu - start.cpu)
            }
        }
        func median(_ samples: [UInt64]) -> String {
            String(format: "%.3f", Double(samples.sorted()[samples.count / 2]) / 1e6)
        }
        print("\(library ? "Library" : "Search") \(pages)x\(width), \(expected.count) unique, " +
              "median of 11: \(median(wall)) ms wall, \(median(cpu)) ms CPU")
    }
}
