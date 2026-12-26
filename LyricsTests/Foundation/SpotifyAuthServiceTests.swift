import Foundation
import Testing
@testable import Lyrics

@Suite("Keychain")
struct KeychainStoreTests {
    /// Under a made-up service, never the app's own, which holds a real sign-in.
    @Test func clearingTakesEveryItemEachTime() {
        let store = KeychainStore(service: "com.lyrics.app.tests.\(UUID().uuidString)")
        let keys = ["refresh_token", "access_token", "expires_at", "scope"]
        // Signed in and out twice; the Mac's keychain deletes one item per call.
        for _ in 0..<2 {
            for key in keys {
                #expect(store.set("value", forKey: key))
            }
            #expect(store.string(forKey: "access_token") == "value")

            store.clearAll()

            #expect(keys.compactMap { store.string(forKey: $0) }.isEmpty)
        }
    }
}

@MainActor
@Suite("Spotify sign-in")
struct SpotifyAuthServiceTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    let spotify = StubSpotify()
    let clock = Clock()
    static let tokenPath = "/api/token"

    /// Signed in, with an access token that ran out a minute ago.
    func expired(_ storage: MemoryTokenStorage? = nil) -> SpotifyAuthService {
        service(storage ?? .signedIn(expiresAt: clock.now.addingTimeInterval(-60)))
    }

    func service(_ storage: MemoryTokenStorage) -> SpotifyAuthService {
        SpotifyAuthService(storage: storage, session: spotify.session, now: { [clock] in clock.now })
    }

    var refreshes: Int { spotify.requests("POST", Self.tokenPath).count }

    @Test func testHostKeepsTheSharedAccountSignedOut() {
        #expect(LyricsApp.isHostingTests)
        #expect(!SpotifyAuthService.shared.isAuthenticated)
    }

    @Test func aRefreshForAnEarlierSignInIsCancelledWithoutLosingTheNewSession() async {
        let storage = MemoryTokenStorage.signedIn(expiresAt: clock.now.addingTimeInterval(-60))
        let auth = expired(storage)
        spotify.stub("POST", Self.tokenPath) { _ in
            _ = storage.set("new-refresh", forKey: "refresh_token")
            _ = storage.set("new-access", forKey: "access_token")
            return .error(401)
        }
        await #expect(throws: CancellationError.self) { _ = try await auth.validAccessToken() }
        #expect(auth.isAuthenticated)
        #expect(storage.string(forKey: "access_token") == "new-access")
        #expect(storage.string(forKey: "refresh_token") == "new-refresh")
        #expect(auth.lastError == nil)
    }

    @Test func aLeftoverAccessTokenAloneIsntASession() {
        #expect(service(.signedIn()).isAuthenticated)
        #expect(!service(MemoryTokenStorage(["access_token": "old", "expires_at": "9999999999"])).isAuthenticated)
        #expect(!service(MemoryTokenStorage()).isAuthenticated)
    }

    @Test func anExpiredTokenIsRefreshed() async throws {
        spotify.stub("POST", Self.tokenPath, json: #"{"access_token": "new-token", "expires_in": 3600}"#)
        let auth = expired()

        #expect(try await auth.validAccessToken() == "new-token")
        // Good for an hour, without asking again.
        #expect(try await auth.validAccessToken() == "new-token")
        #expect(refreshes == 1)
        #expect(auth.isAuthenticated)
        // Everything waits for it, so not for the usual minute.
        #expect(spotify.requests("POST", Self.tokenPath).first?.timeout == 30)
    }

    @Test func aFailingSignInServiceIsLeftAloneForAWhile() async throws {
        spotify.stub(
            "POST", Self.tokenPath,
            StubResponse(status: 503, body: Data("<html>Service Unavailable</html>".utf8)),
            .json(#"{"access_token": "new-token", "expires_in": 3600}"#)
        )
        let auth = expired()

        // The player asks every second.
        for _ in 0..<3 {
            await #expect(throws: AuthError.self) { _ = try await auth.validAccessToken() }
        }
        #expect(refreshes == 1)
        #expect(auth.isAuthenticated)
        #expect(AuthError.unavailable.localizedDescription.contains("isn't answering"))

        clock.now += 6
        #expect(try await auth.validAccessToken() == "new-token")
        #expect(refreshes == 2)
    }

    @Test func aSignInServiceThatSaysWhenIsTakenAtItsWord() async throws {
        spotify.stub("POST", Self.tokenPath, .rateLimited(retryAfter: 120), .json(#"{"access_token": "new-token", "expires_in": 3600}"#))
        let auth = expired()
        await #expect(throws: AuthError.self) { _ = try await auth.validAccessToken() }

        clock.now += 100
        await #expect(throws: AuthError.self) { _ = try await auth.validAccessToken() }
        #expect(refreshes == 1)

        clock.now += 30
        #expect(try await auth.validAccessToken() == "new-token")
    }

    @Test func aSignInServiceThatSaysNowIsStillLeftAloneForAWhile() async throws {
        spotify.stub("POST", Self.tokenPath, .rateLimited(retryAfter: 0), .json(#"{"access_token": "new-token", "expires_in": 3600}"#))
        let auth = expired()
        for _ in 0..<3 {
            await #expect(throws: AuthError.self) { _ = try await auth.validAccessToken() }
        }
        #expect(refreshes == 1)

        clock.now += 6
        #expect(try await auth.validAccessToken() == "new-token")
    }

    @Test func offlineDoesntStartAWait() async throws {
        spotify.stub("POST", Self.tokenPath, .failure(.notConnectedToInternet), .json(#"{"access_token": "new-token", "expires_in": 3600}"#))
        let auth = expired()

        await #expect(throws: URLError.self) { _ = try await auth.validAccessToken() }
        #expect(try await auth.validAccessToken() == "new-token")
    }

    @Test func theWaitGrowsUpToAMinute() {
        #expect((1...6).map { SpotifyAuthService.refreshDelay(afterFailures: $0) } == [5, 10, 20, 40, 60, 60])
    }

    @Test func aRevokedSessionSignsOutAsEnded() async {
        spotify.stub("POST", Self.tokenPath, json: #"{"error": "invalid_grant", "error_description": "Refresh token revoked"}"#, status: 400)
        let storage = MemoryTokenStorage.signedIn(expiresAt: clock.now.addingTimeInterval(-60))
        let auth = expired(storage)
        var endedAtSignOut: Bool?
        // Read as `isAuthenticated` changes, as the app does to tell it from Log Out.
        let observer = auth.$isAuthenticated.dropFirst().sink { _ in endedAtSignOut = auth.sessionEnded }
        defer { observer.cancel() }

        await #expect(throws: AuthError.self) { _ = try await auth.validAccessToken() }

        #expect(!auth.isAuthenticated)
        #expect(endedAtSignOut == true)
        #expect(auth.lastError?.contains("ended the session") == true)
        #expect(storage.string(forKey: "refresh_token") == nil)
    }

    @Test func loggingOutIsntAnEndedSession() {
        let auth = service(.signedIn())
        auth.logout()
        #expect(!auth.isAuthenticated)
        #expect(!auth.sessionEnded)
        #expect(auth.lastError == nil)
    }

    @Test func cancellingOnSpotifysPageSaysNothing() {
        #expect(SpotifyAuthService.message(forCallbackError: "access_denied") == nil)
        #expect(SpotifyAuthService.message(forCallbackError: "server_error")?.contains("server_error") == false)
        #expect(SpotifyAuthService.message(forCallbackError: "invalid_scope")?.contains("invalid_scope") == true)
    }

    @Test func aRefusalSaysWhyRatherThanShowingTheReply() {
        #expect(AuthError.server(403, "Not allowed").localizedDescription == "Spotify refused the sign-in: Not allowed")
        #expect(AuthError.server(403, nil).localizedDescription == "Spotify refused the sign-in: error 403")
    }
}
