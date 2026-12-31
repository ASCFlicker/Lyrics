import Foundation
import Testing
@testable import Lyrics

@MainActor
struct SearchCategoryLikeTests {
    private func song(_ index: Int) -> SearchItem {
        .track(Track(id: String(index), name: "Song", durationMs: 1000, artists: [Artist(name: "A")],
                     album: Album(name: "Album", images: []), uri: "spotify:track:\(index)"))
    }

    @Test func cachedAndPendingRowsSkipTheNeighbors() async {
        let spotify = StubSpotify()
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let batcher = LikeCheckBatcher(library: store, delay: .seconds(60))
        guard case .track(let track) = song(1) else { return }
        var visits = 0
        func nearby() -> [Track] { visits += 1; return [] }
        batcher.rowAppeared(track, nearby: nearby())
        batcher.rowAppeared(track, nearby: nearby())
        store.remember([track.playURI], saved: false)
        await batcher.send()
        batcher.rowAppeared(track, nearby: nearby())
        #expect(visits == 1)
    }

    @Test func scrollingBackChecksOnlyTheMissingWindow() async {
        let spotify = StubSpotify()
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let batcher = LikeCheckBatcher(library: store, delay: .seconds(60))
        let items = (0..<(LibraryStore.cacheLimit + 50)).map(song)
        store.remember(items.map(\.uri), saved: false)
        SearchCategoryView.checkLikes(at: 50, in: items, using: batcher)
        #expect(batcher.waiting.isEmpty)
        SearchCategoryView.checkLikes(at: 49, in: items, using: batcher)
        #expect(batcher.waiting == items[10...49].reversed().map(\.uri))
        spotify.stub("GET", "me/library/contains", json: "[" + Array(repeating: "true", count: 40).joined(separator: ",") + "]")
        await batcher.send()
        #expect(spotify.requests.count == 1)
        #expect(store.savedState(for: items[49].uri) == true)
        #expect(store.savedState(for: items[9].uri) == nil)
    }

    /// Before any of its rows show, in one request with those that ask as they do.
    @Test func aPageThatJustCameIsAskedAboutOnce() async {
        let spotify = StubSpotify()
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let batcher = LikeCheckBatcher(library: store, delay: .seconds(60))
        let items = (0..<20).map(song)
        store.remember(items.prefix(10).map(\.uri), saved: false)
        SearchCategoryView.checkLikes(at: 9, in: items, using: batcher)
        #expect(batcher.waiting.isEmpty)
        SearchCategoryView.checkLastPage(of: items, using: batcher)
        SearchCategoryView.checkLikes(at: 10, in: items, using: batcher)
        #expect(batcher.waiting == items[10...].map(\.uri))
    }

    @Test func accountChangeDropsWaitingRowsAndFailuresCanRetry() async {
        let spotify = StubSpotify()
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let batcher = LikeCheckBatcher(library: store, delay: .seconds(60))
        let items = (0..<10).map(song)
        SearchCategoryView.checkLikes(at: 0, in: items, using: batcher)
        store.clear()
        await batcher.send()
        #expect(spotify.requests.isEmpty)

        spotify.stub("GET", "me/library/contains", .error(500), .json("[true,false]"))
        store.remember(items.dropFirst(2).map(\.uri), saved: true)
        SearchCategoryView.checkLikes(at: 0, in: items, using: batcher)
        await batcher.send()
        #expect(store.savedState(for: items[0].uri) == nil)
        SearchCategoryView.checkLikes(at: 0, in: items, using: batcher)
        await batcher.send()
        #expect(spotify.requests.count == 2)
        #expect(store.savedState(for: items[0].uri) == true)
        #expect(store.savedState(for: items[1].uri) == false)
    }

    #if SEARCH_LIKES_BENCHMARK
    // xcodebuild test -scheme Lyrics -destination 'platform=macOS' -jobs 3 -derivedDataPath "$(mktemp -d)" \
    //   -only-testing:LyricsTests/SearchCategoryLikeTests SWIFT_OPTIMIZATION_LEVEL=-O \
    //   'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG SEARCH_LIKES_BENCHMARK'
    @Test func scrollBenchmark() async throws {
        for count in [10, 100, 1000] {
            let items = (0..<count).map(song)
            let pages = stride(from: 10, through: count, by: 10).map { Array(items.prefix($0)) }
            for run in 0...5 {
                for baseline in [true, false] {
                    let spotify = StubSpotify()
                    spotify.stub("GET", "me/library/contains") { request in
                        let uris = request.query["uris"]!.split(separator: ",")
                        return .json("[" + uris.map { "02468".contains($0.last!) ? "true" : "false" }.joined(separator: ",") + "]")
                    }
                    let store = LibraryStore(api: spotify.api, isDemo: false)
                    // First five answers came from the overview.
                    for i in 0..<5 { store.remember([items[i].uri], saved: i.isMultiple(of: 2)) }
                    let batcher = LikeCheckBatcher(library: store, delay: .zero)
                    var wrong = 0
                    func show(_ index: Int, in loaded: [SearchItem]) async {
                        SearchCategoryView.checkLikes(at: index, in: loaded, using: batcher)
                        if !batcher.waiting.isEmpty { await batcher.send() }
                        if store.savedState(for: loaded[index].uri) != index.isMultiple(of: 2) { wrong += 1 }
                    }

                    let start = ContinuousClock.now
                    var next = 0
                    for page in pages {
                        if baseline {
                            // The former task id and its body each collected the URIs.
                            let id = SongQuickActions.urisToCheck(in: page)
                            precondition(id.count == page.count)
                            try await store.refresh(SongQuickActions.urisToCheck(in: page))
                        } else {
                            // Finish the next page immediately when the prefetch row appears.
                            let end = page.count == count ? count : page.count - SearchCategoryLoader.prefetchDistance + 1
                            for i in next..<end { await show(i, in: page) }
                            next = end
                        }
                    }
                    let elapsed = start.duration(to: .now)
                    // Reverse scrolling never changed the old task id. Evictions stayed unknown.
                    let forward = spotify.requests.count
                    if !baseline {
                        for i in items.indices.reversed() { await show(i, in: items) }
                    }
                    let sizes = spotify.requests.map { $0.query["uris"]!.split(separator: ",").count }
                    #expect(sizes.allSatisfy { (1...40).contains($0) })
                    #expect(wrong == 0)
                    let expected = pages.map { baseline ? max(10, $0.count - LibraryStore.cacheLimit) : 10 }
                    #expect(sizes.prefix(forward).reduce(0, +) == expected.reduce(0, +) - 5)
                    #expect(forward == expected.map { ($0 + 39) / 40 }.reduce(0, +))
                    #expect(sizes.dropFirst(forward).reduce(0, +) == (baseline ? 0 : max(0, count - LibraryStore.cacheLimit)))
                    print("likes \(count) \(run) \(baseline ? "before" : "after") \(elapsed) forward \(forward) \(sizes.prefix(forward).reduce(0, +)) reverse \(sizes.count - forward) \(sizes.dropFirst(forward).reduce(0, +))")
                }
            }
        }
    }
    #endif
}
