import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("LibraryStore")
struct LibraryStoreTests {
    let spotify = StubSpotify()

    func makeStore() -> LibraryStore {
        LibraryStore(api: spotify.api, isDemo: false)
    }

    @Test func asksOnceThenAnswersFromTheCache() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")
        let store = makeStore()
        #expect(store.savedState(for: "spotify:track:a") == nil)

        #expect(try await store.isSaved("spotify:track:a"))
        #expect(try await store.isSaved("spotify:track:a"))

        #expect(store.savedState(for: "spotify:track:a") == true)
        #expect(spotify.requests.count == 1)
    }

    @Test func checksManyURIsFortyAtATime() async throws {
        // The requests go out together and may arrive in any order, so each is answered from
        // its own URIs: even-numbered songs are saved.
        spotify.stub("GET", "me/library/contains") { request in
            let uris = request.query["uris"]?.split(separator: ",") ?? []
            let answers = uris.map { uri in Int(uri.split(separator: ":").last ?? "").map { $0 % 2 == 0 } ?? false }
            return .json("[" + answers.map { $0 ? "true" : "false" }.joined(separator: ",") + "]")
        }
        let store = makeStore()
        let uris = (0..<85).map { "spotify:track:\($0)" }

        try await store.refresh(uris + uris.prefix(3))

        let requests = spotify.requests
        #expect(requests.count == 3)
        #expect(requests.compactMap { $0.query["uris"]?.split(separator: ",").count }.sorted() == [5, 40, 40])
        #expect(store.savedState(for: "spotify:track:0") == true)
        #expect(store.savedState(for: "spotify:track:41") == false)
        #expect(store.savedState(for: "spotify:track:84") == true)
        // Each song was asked about once, the repeats too.
        let asked = requests.flatMap { $0.query["uris"]?.split(separator: ",").map(String.init) ?? [] }
        #expect(asked.sorted() == uris.sorted())
    }

    @Test func onlyAsksAboutWhatIsntCached() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: true)

        try await store.refresh(["spotify:track:a", "spotify:track:b"])

        #expect(spotify.requests.first?.query["uris"] == "spotify:track:b")
        #expect(store.savedState(for: "spotify:track:b") == false)
    }

    @Test func simultaneousChecksShareOneRequest() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")
        let store = makeStore()

        async let first = store.isSaved("spotify:track:a")
        async let second = store.isSaved("spotify:track:a")
        let answers = try await [first, second]

        #expect(answers == [true, true])
        #expect(spotify.requests.count == 1)
    }

    @Test func toggleSavesSomethingNotSaved() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .json("", status: 200))
        let store = makeStore()

        let isSaved = try await store.toggleSaved("spotify:album:x")

        #expect(isSaved)
        #expect(store.savedState(for: "spotify:album:x") == true)
        #expect(store.revision == 1)
        #expect(spotify.requests("PUT", "me/library").first?.query["uris"] == "spotify:album:x")
    }

    @Test func toggleRemovesSomethingSaved() async throws {
        spotify.stub("DELETE", "me/library", .json("", status: 200))
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: true)

        let isSaved = try await store.toggleSaved("spotify:track:a")

        #expect(!isSaved)
        #expect(store.savedState(for: "spotify:track:a") == false)
        // Known already, so no check was sent.
        #expect(spotify.requests.map(\.method) == ["DELETE"])
    }

    @Test func aRefusedChangeIsPutBack() async throws {
        spotify.stub("PUT", "me/library", .error(403, message: "Insufficient client scope"))
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: false)

        await #expect(throws: SpotifyAPIError.self) {
            try await store.toggleSaved("spotify:track:a")
        }

        #expect(store.savedState(for: "spotify:track:a") == false)
        #expect(store.revision == 0)
    }

    @Test func aRefusedChangeForgetsWhatWasntKnown() async throws {
        spotify.stub("DELETE", "me/library", .error(500))
        let store = makeStore()

        await #expect(throws: SpotifyAPIError.self) {
            try await store.setSaved(false, uris: ["spotify:show:s"])
        }

        #expect(store.savedState(for: "spotify:show:s") == nil)
    }

    @Test func aFailedCheckCachesNothing() async throws {
        spotify.stub("GET", "me/library/contains", .error(500), .json("[true]"))
        let store = makeStore()

        await #expect(throws: SpotifyAPIError.self) {
            try await store.isSaved("spotify:track:a")
        }
        #expect(store.savedState(for: "spotify:track:a") == nil)

        // Asking again tries Spotify again.
        #expect(try await store.isSaved("spotify:track:a"))
    }

    @Test func savesManyFortyAtATime() async throws {
        spotify.stub("PUT", "me/library", .json("", status: 200))
        let store = makeStore()
        let uris = (0..<45).map { "spotify:track:\($0)" }

        try await store.setSaved(true, uris: uris)

        #expect(spotify.requests("PUT", "me/library").count == 2)
        #expect(uris.allSatisfy { store.savedState(for: $0) == true })
    }

    @Test func theCacheKeepsTheNewestAnswers() {
        let store = makeStore()
        let uris = (0..<(LibraryStore.cacheLimit + 10)).map { "spotify:track:\($0)" }

        store.remember(uris, saved: true)

        #expect(store.savedStates.count == LibraryStore.cacheLimit)
        #expect(store.savedState(for: "spotify:track:0") == nil)
        #expect(store.savedState(for: uris.last!) == true)
    }

    @Test func demoModeNeverCallsSpotify() async throws {
        let store = LibraryStore(api: spotify.api, isDemo: true)

        #expect(try await store.isSaved("spotify:track:a") == false)
        #expect(try await store.toggleSaved("spotify:track:a"))

        #expect(spotify.requests.isEmpty)
    }

    @Test func clearDropsInFlightChecks() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")
        let store = makeStore()

        await spotify.tokens.hold()
        let check = Task { try await store.refresh(["spotify:track:a"]) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        store.clear()
        await spotify.tokens.releaseAll()
        _ = try? await check.value

        #expect(store.savedState(for: "spotify:track:a") == nil)
        #expect(store.savedStates.isEmpty)
    }

    @Test func aCheckAnsweredAfterASaveKeepsTheSave() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .noContent)
        let store = makeStore()
        await spotify.tokens.hold()

        let check = Task { try await store.refresh(["spotify:track:a"]) }
        while await spotify.tokens.waiting < 1 { await Task.yield() }
        let save = Task { try await store.setSaved(true, uris: ["spotify:track:a"]) }
        while await spotify.tokens.waiting < 2 { await Task.yield() }
        #expect(store.isChanging("spotify:track:a"))
        await spotify.tokens.releaseAll()

        try await save.value
        try await check.value
        #expect(store.savedState(for: "spotify:track:a") == true)
        #expect(!store.isChanging("spotify:track:a"))
    }

    @Test func aCheckStillAnswersSongsNotChangedMeanwhile() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false, true]")
        spotify.stub("PUT", "me/library", .noContent)
        let store = makeStore()
        await spotify.tokens.hold()

        let check = Task { try await store.refresh(["spotify:track:a", "spotify:track:b"]) }
        while await spotify.tokens.waiting < 1 { await Task.yield() }
        let save = Task { try await store.setSaved(true, uris: ["spotify:track:a"]) }
        while await spotify.tokens.waiting < 2 { await Task.yield() }
        await spotify.tokens.releaseAll()

        try await save.value
        try await check.value
        #expect(store.savedState(for: "spotify:track:a") == true)
        #expect(store.savedState(for: "spotify:track:b") == true)
    }

    @Test func aFailedSaveIsNoLongerChanging() async throws {
        spotify.stub("PUT", "me/library", .error(500, message: "Server error"))
        let store = makeStore()

        await #expect(throws: (any Error).self) {
            try await store.setSaved(true, uris: ["spotify:track:a"])
        }

        #expect(!store.isChanging("spotify:track:a"))
        #expect(store.savedState(for: "spotify:track:a") == nil)
    }
}
