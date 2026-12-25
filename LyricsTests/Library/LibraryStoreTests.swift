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

    /// Someone else signs in while the change waits for a token, which is then theirs.
    @Test(arguments: [true, false])
    func aChangeIsNeverMadeInTheNextAccount(saved: Bool) async {
        var signIn = 0
        spotify.stub(saved ? "PUT" : "DELETE", "me/library", .noContent)
        let store = LibraryStore(api: spotify.api, isDemo: false) { signIn }
        await spotify.tokens.hold()
        let change = Task { try await store.setSaved(saved, uris: ["spotify:track:a"]) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        store.clear()
        signIn = 1
        await spotify.tokens.switchAccount()
        await spotify.tokens.releaseAll()

        await #expect(throws: CancellationError.self) { try await change.value }
        #expect(spotify.requests.isEmpty)
        #expect(store.savedState(for: "spotify:track:a") == nil)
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

    @Test func aRepeatedURIIsWrittenAndAnnouncedOnce() async throws {
        spotify.stub("PUT", "me/library", .noContent, .error(500))
        let store = makeStore()
        var changes: [LibraryChange] = []
        let listening = store.changes.sink { changes.append($0) }
        defer { listening.cancel() }
        let uri = "spotify:artist:ar1"

        try await store.setSaved(true, uris: Array(repeating: uri, count: 41))

        #expect(spotify.requests.map { $0.query["uris"] } == [uri])
        #expect(changes == [LibraryChange(uris: [uri], saved: true)])
        #expect(!store.isChanging(uri))
    }

    @Test func immediateForcedChecksDoNotReuseFinishedRequests() async throws {
        spotify.stub("GET", "me/library/contains", .json("[false]"), .json("[true]"))
        let store = makeStore()
        let uri = "spotify:artist:ar1"
        try await store.refresh([uri])
        #expect(store.savedState(for: uri) == false)
        try await store.refresh([uri], force: true)
        #expect(store.savedState(for: uri) == true)
        #expect(spotify.requests.count == 2)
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

    @Test func changesSayWhatWasSavedAndRemoved() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        spotify.stub("DELETE", "me/library", .noContent)
        let store = makeStore()
        var changes: [LibraryChange] = []
        let watching = store.changes.sink { changes.append($0) }
        defer { watching.cancel() }

        try await store.setSaved(true, uris: ["spotify:track:a", "spotify:track:b"])
        try await store.setSaved(false, uris: ["spotify:track:a"])

        #expect(changes == [
            LibraryChange(uris: ["spotify:track:a", "spotify:track:b"], saved: true),
            LibraryChange(uris: ["spotify:track:a"], saved: false),
        ])
    }

    @Test func aBatchThatStopsMidwayKeepsWhatWasSaved() async throws {
        spotify.stub("PUT", "me/library", .noContent, .error(500))
        let store = makeStore()
        let uris = (0..<45).map { "spotify:track:\($0)" }
        var changes: [LibraryChange] = []
        let watching = store.changes.sink { changes.append($0) }
        defer { watching.cancel() }

        await #expect(throws: SpotifyAPIError.self) {
            try await store.setSaved(true, uris: uris)
        }

        #expect(store.savedState(for: "spotify:track:39") == true)
        #expect(store.savedState(for: "spotify:track:40") == nil)
        #expect(changes == [LibraryChange(uris: Array(uris.prefix(40)), saved: true)])
    }

    // MARK: Quick changes to the same song

    /// Saves, then removes before the save has gone out.
    func saveThenRemove(_ store: LibraryStore) async -> (save: Task<Void, Error>, remove: Task<Void, Error>) {
        await spotify.tokens.hold()
        let save = Task { try await store.setSaved(true, uris: ["spotify:track:a"]) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let remove = Task { try await store.setSaved(false, uris: ["spotify:track:a"]) }
        #expect(await waitUntil { store.savedState(for: "spotify:track:a") == false })
        return (save, remove)
    }

    @Test func aRemovalWaitsForTheSaveBeforeIt() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        spotify.stub("DELETE", "me/library", .noContent)
        let store = makeStore()
        let (save, remove) = await saveThenRemove(store)

        for _ in 0..<5 { await Task.yield() }
        #expect(await spotify.tokens.waiting == 1)
        #expect(store.isChanging("spotify:track:a"))
        await spotify.tokens.releaseAll()
        try await save.value
        try await remove.value

        #expect(spotify.requests.map(\.method) == ["PUT", "DELETE"])
        #expect(store.savedState(for: "spotify:track:a") == false)
        #expect(!store.isChanging("spotify:track:a"))
    }

    @Test func aRefusedSaveDoesntUndoTheRemovalAfterIt() async throws {
        spotify.stub("PUT", "me/library", .error(500))
        spotify.stub("DELETE", "me/library", .noContent)
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: true)
        let (save, remove) = await saveThenRemove(store)

        await spotify.tokens.releaseAll()
        _ = try? await save.value
        try await remove.value

        #expect(store.savedState(for: "spotify:track:a") == false)
    }

    @Test func aRefusedRemovalGoesBackToTheSaveBeforeIt() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        spotify.stub("DELETE", "me/library", .error(500))
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: false)
        let (save, remove) = await saveThenRemove(store)

        await spotify.tokens.releaseAll()
        try await save.value
        _ = try? await remove.value

        // The save did go through.
        #expect(store.savedState(for: "spotify:track:a") == true)
    }

    @Test func twoRefusedChangesGoBackToTheStart() async throws {
        spotify.stub("PUT", "me/library", .error(500))
        spotify.stub("DELETE", "me/library", .error(500))
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: false)
        let (save, remove) = await saveThenRemove(store)

        await spotify.tokens.releaseAll()
        _ = try? await save.value
        _ = try? await remove.value

        #expect(store.savedState(for: "spotify:track:a") == false)
        #expect(store.revision == 0)
    }

    @Test func aChangeWaitingWhenSigningOutIsDropped() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        spotify.stub("DELETE", "me/library", .noContent)
        let store = makeStore()
        let (save, remove) = await saveThenRemove(store)

        store.clear()
        await spotify.tokens.releaseAll()
        _ = try? await save.value
        _ = try? await remove.value

        // The removal was for the account before.
        #expect(spotify.requests("DELETE", "me/library").isEmpty)
        #expect(store.savedStates.isEmpty)
        #expect(store.revision == 0)
        #expect(!store.isChanging("spotify:track:a"))
    }

    @Test func aRefusedChangeFromBeforeSigningOutLeavesTheNewAccountAlone() async throws {
        spotify.stub("PUT", "me/library", .error(500))
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: false)
        await spotify.tokens.hold()
        let save = Task { try await store.setSaved(true, uris: ["spotify:track:a"]) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        store.clear()
        store.remember(["spotify:track:a"], saved: true)
        await spotify.tokens.releaseAll()
        _ = try? await save.value

        #expect(store.savedState(for: "spotify:track:a") == true)
    }

    // MARK: Answers from elsewhere

    @Test func aListAskedForBeforeARemovalDoesntPutTheSongBack() async throws {
        spotify.stub("DELETE", "me/library", .noContent)
        let store = makeStore()
        store.remember(["spotify:track:a"], saved: true)
        let asked = store.snapshot()

        try await store.setSaved(false, uris: ["spotify:track:a"])
        store.remember(["spotify:track:a", "spotify:track:b"], saved: true, asOf: asked)

        #expect(store.savedState(for: "spotify:track:a") == false)
        #expect(store.savedState(for: "spotify:track:b") == true)
    }

    @Test func aListAskedForBeforeSigningOutIsForgotten() {
        let store = makeStore()
        let asked = store.snapshot()

        store.clear()
        store.remember(["spotify:track:a"], saved: true, asOf: asked)

        #expect(store.savedStates.isEmpty)
    }

    @Test func forcingAsksAboutWhatIsKnown() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        let store = makeStore()
        store.remember(["spotify:artist:x"], saved: true)

        try await store.refresh(["spotify:artist:x"], force: true)

        #expect(store.savedState(for: "spotify:artist:x") == false)
    }
}
