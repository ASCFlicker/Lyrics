import Foundation

// Only the loading dependencies. Serve predecoded pages on the main actor.
enum SpotifyAPIError: Error { case badResponse }
extension Error { var isCancellation: Bool { self is CancellationError } }

@MainActor final class PlayService {
    static let shared = PlayService()
    func announce(error: String) { fatalError() }
}

@MainActor final class PlaylistService {
    static let shared = PlaylistService()
    let api = SpotifyAPI()
    let currentSignIn: Int? = 1
    let knownUserID = "me"
    let addedSnapshots: [String: String] = [:]
    func currentUserID() async -> String? { knownUserID }
}

@MainActor final class SpotifyAPI {
    var first: Playlist?
    var pages: [Int: Page<PlaylistItem>] = [:]
    func playlist(id: String) async throws -> Playlist? { first }
    func playlistItems(id: String, offset: Int) async throws -> Page<PlaylistItem>? { pages[offset] }
}

@main struct Run {
    @MainActor static func main() async throws {
        let api = PlaylistService.shared.api
        let size = 50
        for count in [1_000, 10_000] {
            let ids = (0..<count).map { "syntheticTrackNumber\($0)" }
            for offset in stride(from: 0, to: count, by: size) {
                let page = PlaylistJSON.page(Array(ids[offset..<(offset + size)]), offset: offset, total: count)
                if offset == 0 {
                    api.first = try JSONDecoder().decode(Playlist.self, from: Data(PlaylistJSON.playlist(items: page).utf8))
                } else {
                    api.pages[offset] = try JSONDecoder().decode(Page<PlaylistItem>.self, from: Data(page.utf8))
                }
            }

            // Discard one warmup. Time only the appends, then check every row.
            var times = [Duration]()
            for i in 0...7 {
                let model = PlaylistPageModel(id: "pl1")
                await model.loadIfNeeded()
                precondition(model.entries.count == size)
                let t = await ContinuousClock().measure {
                    for _ in 1..<(count / size) { await model.loadMore() }
                }
                precondition(!model.hasMore && !model.loadingMoreFailed && model.total == count)
                precondition(model.entries.map(\.item.track?.id) == ids)
                if i > 0 { times.append(t) }
            }
            print("\(count) rows, median \(times.sorted()[3]), samples \(times)")
        }
    }
}
