import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Like button")
struct LikedTracksTests {
    let spotify = StubSpotify()

    @Test func checkAsksOnceAndCaches() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")
        let liked = LikedTracks(api: spotify.api)

        await liked.check("spotify:track:tr1")
        await liked.check("spotify:track:tr1")

        #expect(liked.isSaved("spotify:track:tr1") == true)
        let requests = spotify.requests("GET", "me/library/contains")
        #expect(requests.count == 1)
        #expect(requests.first?.query["uris"] == "spotify:track:tr1")
    }

    @Test func failedCheckLeavesItUnknown() async throws {
        spotify.stub("GET", "me/library/contains", .error(403, message: "Insufficient client scope"))
        let liked = LikedTracks(api: spotify.api)

        await liked.check("spotify:track:tr1")

        #expect(liked.isSaved("spotify:track:tr1") == nil)
    }

    @Test func localFilesAreNeverChecked() async throws {
        let liked = LikedTracks(api: spotify.api)

        await liked.check("spotify:local:a:b:c:100")

        #expect(spotify.requests.isEmpty)
        #expect(liked.isSaved("spotify:local:a:b:c:100") == nil)
    }

    @Test func likingSavesWithPut() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .noContent)
        let liked = LikedTracks(api: spotify.api)
        await liked.check("spotify:track:tr1")

        await liked.toggle("spotify:track:tr1")

        #expect(liked.isSaved("spotify:track:tr1") == true)
        #expect(spotify.requests("PUT", "me/library").first?.query["uris"] == "spotify:track:tr1")
        #expect(liked.pending.isEmpty)
    }

    @Test func unlikingRemovesWithDelete() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")
        spotify.stub("DELETE", "me/library", .noContent)
        let liked = LikedTracks(api: spotify.api)
        await liked.check("spotify:track:tr1")

        await liked.toggle("spotify:track:tr1")

        #expect(liked.isSaved("spotify:track:tr1") == false)
        #expect(spotify.requests("DELETE", "me/library").count == 1)
    }

    @Test func refusedChangeIsUndone() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .error(403, message: "Insufficient client scope"))
        let liked = LikedTracks(api: spotify.api)
        await liked.check("spotify:track:tr1")

        await liked.toggle("spotify:track:tr1")

        #expect(liked.isSaved("spotify:track:tr1") == false)
        #expect(liked.errorMessage != nil)
    }

    @Test func toggleBeforeTheAnswerDoesNothing() async throws {
        let liked = LikedTracks(api: spotify.api)

        await liked.toggle("spotify:track:tr1")

        #expect(spotify.requests.isEmpty)
    }

    @Test func sharedStoreSyncsSavedStateAndRevision() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .noContent)
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let liked = LikedTracks(api: spotify.api, store: store)

        await liked.check("spotify:track:tr1")
        #expect(liked.isSaved("spotify:track:tr1") == false)
        #expect(store.savedState(for: "spotify:track:tr1") == false)

        await liked.toggle("spotify:track:tr1")
        #expect(liked.isSaved("spotify:track:tr1") == true)
        #expect(store.savedState(for: "spotify:track:tr1") == true)
        #expect(store.revision == 1)
    }

    @Test func heartAsksAgainWhenTheStoreForgetsTheSong() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let liked = LikedTracks(api: spotify.api, store: store)
        #expect(liked.needsCheck("spotify:track:tr1"))

        await liked.check("spotify:track:tr1")
        #expect(!liked.needsCheck("spotify:track:tr1"))

        // Signing in again clears the store mid-song.
        store.clear()
        #expect(liked.isSaved("spotify:track:tr1") == nil)
        #expect(liked.needsCheck("spotify:track:tr1"))

        await liked.check("spotify:track:tr1")
        #expect(liked.isSaved("spotify:track:tr1") == true)
        #expect(spotify.requests("GET", "me/library/contains").count == 2)
    }

    @Test func localFilesNeverNeedAnAnswer() {
        let liked = LikedTracks(api: spotify.api, store: LibraryStore(api: spotify.api, isDemo: false))

        #expect(!liked.needsCheck("spotify:local:Artist:Album:Song:180"))
    }

    @Test func theHeartKeepsAskingUntilItKnows() async {
        spotify.stub("GET", "me/library/contains", .error(500), .error(500), .json("[true]"))
        let liked = LikedTracks(api: spotify.api, store: LibraryStore(api: spotify.api, isDemo: false))

        await liked.checkUntilKnown("spotify:track:tr1", waits: [.milliseconds(1)])

        #expect(liked.isSaved("spotify:track:tr1") == true)
        #expect(spotify.requests("GET", "me/library/contains").count == 3)
    }

    @Test func theHeartStopsAskingWhenItsNotAllowed() async {
        spotify.stub("GET", "me/library/contains", .error(403, message: "Insufficient client scope"))
        let liked = LikedTracks(api: spotify.api, store: LibraryStore(api: spotify.api, isDemo: false))

        await liked.checkUntilKnown("spotify:track:tr1", waits: [.milliseconds(1)])

        #expect(spotify.requests("GET", "me/library/contains").count == 1)
    }

    @Test func theHeartStopsAskingWhenTheSongChanges() async {
        spotify.stub("GET", "me/library/contains", .error(500))
        let liked = LikedTracks(api: spotify.api, store: LibraryStore(api: spotify.api, isDemo: false))

        let check = Task { await liked.checkUntilKnown("spotify:track:tr1", waits: [.seconds(60)]) }
        #expect(await waitUntil { !spotify.requests.isEmpty })
        check.cancel()
        await check.value

        #expect(spotify.requests.count == 1)
    }
}
