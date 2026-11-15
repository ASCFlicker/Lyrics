import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("PagedLoader")
struct PagedLoaderTests {
    let spotify = StubSpotify()

    func makeLoader() -> PagedLoader<SimplifiedPlaylist> {
        PagedLoader(api: spotify.api) { try await $0.get("me/playlists") }
    }

    @Test func loadsTheFirstPageOnce() async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let loader = makeLoader()

        await loader.loadIfNeeded()
        await loader.loadIfNeeded()

        #expect(loader.items.map(\.id) == ["pl1", "pl2"])
        #expect(loader.total == 3)
        #expect(loader.hasMore)
        #expect(spotify.requests.count == 1)
    }

    @Test func loadsMoreOnlyNearTheEnd() async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let loader = makeLoader()
        await loader.loadIfNeeded()
        spotify.stub("GET", "me/playlists", fixture: "playlists_page2")

        await loader.loadMore(after: 1)
        #expect(loader.items.map(\.id) == ["pl1", "pl2", "pl3"])
        #expect(!loader.hasMore)

        // Nothing more to load.
        await loader.loadMore(after: 2)
        #expect(spotify.requests.count == 2)
    }

    @Test func failureShowsTheError() async {
        spotify.stub("GET", "me/playlists", .error(500, message: "Server error"))
        let loader = makeLoader()

        await loader.loadIfNeeded()

        if case .failed(let message) = loader.state {
            #expect(message.contains("500"))
        } else {
            Issue.record("Expected a failure, got \(loader.state)")
        }
        #expect(loader.items.isEmpty)
    }

    @Test func reloadReplacesTheList() async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let loader = makeLoader()
        await loader.loadIfNeeded()
        spotify.stub("GET", "me/playlists", fixture: "playlists_page2")

        await loader.reload()

        #expect(loader.items.map(\.id) == ["pl3"])
    }
}
