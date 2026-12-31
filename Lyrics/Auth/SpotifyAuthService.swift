import AuthenticationServices
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class SpotifyAuthService: NSObject, ObservableObject {
    static let shared = SpotifyAuthService()

    @Published private(set) var isAuthenticated = false
    @Published private(set) var isAuthenticating = false
    @Published var lastError: String?
    /// False for sessions signed in before playback control was added; signing in again grants it.
    @Published private(set) var canControlPlayback = false
    /// Scopes the app asks for that this session wasn't granted, because it was signed in
    /// before they were added. Signing in again grants them all at once.
    @Published private(set) var missingScopes: Set<String> = []
    /// Bumped on each completed sign-in, which may be a different account ("Not you?").
    @Published private(set) var signInGeneration = 0
    /// Identifies the session across suspension points, including logout without another sign-in.
    var currentSignIn: Int? { isAuthenticated ? signInGeneration : nil }
    /// Set before `isAuthenticated` goes false when the session ended by itself (Spotify revoked
    /// it, or it expired) rather than with Log Out: the same person most likely signs in again.
    private(set) var sessionEnded = false

    private var codeVerifier: String?
    /// The `state` sent with the sign-in; the callback must bring it back unchanged.
    private var expectedState: String?
    private var authSession: ASWebAuthenticationSession?
    private var presentationContext: AuthPresentationContext?
    /// The refresh in flight, shared by everyone who needs a token meanwhile, so the refresh
    /// token isn't spent twice.
    private var refreshTask: Task<Void, Error>?
    /// After Spotify's sign-in service failed to answer a refresh (a 429 or 5xx): when to ask it
    /// again, and how many times in a row it failed. Until then a refresh fails here, as the
    /// player asks for a token every second.
    private var refreshBlockedUntil: Date?
    private var failedRefreshes = 0

    private let storage: any TokenStorage
    private let session: URLSession
    private let now: () -> Date

    /// Everything the app asks for. Browsing features don't add scopes of their own, so people
    /// only have to sign in again once (feature 7 adds `app-remote-control`).
    nonisolated static let requiredScopes = [
        "user-read-currently-playing",
        "user-read-playback-state",
        "user-modify-playback-state",
        "user-library-read",
        "user-library-modify",
        "playlist-read-private",
        "playlist-read-collaborative",
        "playlist-modify-private",
        "playlist-modify-public",
        "user-follow-read",
        "user-follow-modify",
        "user-read-recently-played",
        "user-top-read"
    ]

    private var scopes: String { Self.requiredScopes.joined(separator: " ") }

    /// This session lacks scopes the app now asks for (see `missingScopes`).
    var needsReauthorization: Bool { isAuthenticated && !missingScopes.isEmpty }

    private enum Keys {
        static let accessToken = "access_token"
        static let refreshToken = "refresh_token"
        static let expiresAt = "expires_at"
        static let scope = "scope"
    }

    override private convenience init() {
        #if DEBUG
        // The offline demo has its own player and never needs the listener's credentials.
        if DemoSong.isActive {
            self.init(storage: SignedOutStorage())
            return
        }
        #endif
        // Views constructed in unit tests can initialize the singleton even without a root view.
        if LyricsApp.isHostingTests {
            self.init(storage: SignedOutStorage())
        } else {
            self.init(storage: KeychainStore.spotify)
        }
    }

    private struct SignedOutStorage: TokenStorage {
        func set(_ value: String, forKey key: String) -> Bool { false }
        func string(forKey key: String) -> String? { nil }
        func delete(forKey key: String) {}
        func clearAll() {}
    }

    /// Tests pass their own storage, session and clock; the app uses `shared`.
    init(storage: any TokenStorage, session: URLSession = .spotify, now: @escaping () -> Date = Date.init) {
        self.storage = storage
        self.session = session
        self.now = now
        super.init()
        isAuthenticated = hasSavedSession
        applyGrantedScopes(storage.string(forKey: Keys.scope))
        #if DEBUG
        if DemoSong.isActive {
            // The demo's controls act on its local clock, so no Spotify scope is needed.
            canControlPlayback = true
            missingScopes = []
        }
        #endif
    }

    /// Whether a session is saved. By the refresh token, which keeps one going: an access token
    /// alone (what logging out used to leave behind on the Mac) lasts an hour at most.
    private var hasSavedSession: Bool {
        storage.string(forKey: Keys.refreshToken) != nil
    }

    func login() {
        guard !isAuthenticating else { return }
        guard Config.isConfigured else {
            lastError = "Set your Spotify Client ID in Config.plist"
            return
        }

        lastError = nil
        isAuthenticating = true

        let verifier = PKCE.makeCodeVerifier()
        codeVerifier = verifier
        let challenge = PKCE.makeCodeChallenge(from: verifier)
        let state = UUID().uuidString
        expectedState = state

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Config.spotifyClientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Config.spotifyRedirectURI.absoluteString),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            // Always show Spotify's consent page so "Not you?" can switch accounts.
            URLQueryItem(name: "show_dialog", value: "true")
        ]

        guard let url = components.url else {
            finishLogin()
            lastError = "Could not build authorization URL"
            return
        }

        let context = AuthPresentationContext()
        presentationContext = context

        let session = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: Config.spotifyRedirectURI.scheme
        ) { [weak self] callbackURL, error in
            Task { @MainActor in
                guard let self, self.expectedState == state else { return }
                // Not until the token exchange is done, so the button can't start a second sign-in.
                defer {
                    if self.expectedState == state { self.finishLogin() }
                }
                if let error {
                    if (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        return
                    }
                    self.lastError = error.localizedDescription
                    return
                }
                guard let callbackURL else {
                    self.lastError = "No callback URL returned"
                    return
                }
                await self.handleCallback(callbackURL)
            }
        }
        session.presentationContextProvider = context
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        if !session.start() {
            // The completion handler never runs in this case.
            finishLogin()
            lastError = "Couldn't open the Spotify sign-in page"
        }
    }

    private func finishLogin() {
        isAuthenticating = false
        expectedState = nil
        codeVerifier = nil
        authSession = nil
        presentationContext = nil
    }

    func logout() {
        // An explicit logout also abandons a browser or code exchange still in flight.
        authSession?.cancel()
        finishLogin()
        cancelRefresh()
        sessionEnded = false
        signOut()
    }

    /// Signs out because Spotify won't renew the session, and says so on the login screen.
    private func endSession() {
        sessionEnded = true
        signOut()
        lastError = "Spotify ended the session. Connect again to continue."
    }

    private func signOut() {
        storage.clearAll()
        refreshBlockedUntil = nil
        failedRefreshes = 0
        isAuthenticated = false
        canControlPlayback = false
        missingScopes = []
        lastError = nil
    }

    func validAccessToken() async throws -> String {
        if let token = storage.string(forKey: Keys.accessToken),
           let expiresRaw = storage.string(forKey: Keys.expiresAt),
           let expiresAt = TimeInterval(expiresRaw),
           now().timeIntervalSince1970 < expiresAt - 60 {
            return token
        }
        try await refreshAccessToken()
        guard let token = storage.string(forKey: Keys.accessToken) else {
            throw AuthError.missingToken
        }
        return token
    }

    /// Marks `token` expired after Spotify rejected it, so the next call refreshes it.
    func invalidateAccessToken(_ token: String) {
        guard storage.string(forKey: Keys.accessToken) == token else { return }
        storage.delete(forKey: Keys.expiresAt)
    }

    private func handleCallback(_ url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            lastError = "Invalid callback URL"
            return
        }
        let state = components.queryItems?.first(where: { $0.name == "state" })?.value
        guard let state, state == expectedState else {
            lastError = "Sign-in response didn't match the request; try again"
            return
        }
        if let error = components.queryItems?.first(where: { $0.name == "error" })?.value {
            lastError = Self.message(forCallbackError: error)
            return
        }
        guard let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            lastError = "Authorization code missing"
            return
        }
        do {
            try await exchangeCode(code, state: state)
            sessionEnded = false
            lastError = nil
            signInGeneration += 1
            isAuthenticated = true
        } catch {
            guard state == expectedState else { return }
            lastError = error.localizedDescription
            // Signing in again to add playback control keeps the session that's still saved.
            isAuthenticated = hasSavedSession
        }
    }

    /// What to show for the `error` Spotify's sign-in page came back with; `nil` for Cancel on
    /// it, which means the same as closing the page.
    nonisolated static func message(forCallbackError code: String) -> String? {
        switch code {
        case "access_denied": nil
        case "server_error", "temporarily_unavailable": "Spotify couldn't sign you in just now. Try again in a moment."
        default: "Spotify refused the sign-in (\(code))."
        }
    }

    private func exchangeCode(_ code: String, state: String) async throws {
        guard let verifier = codeVerifier else { throw AuthError.missingVerifier }

        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Config.spotifyRedirectURI.absoluteString,
            "client_id": Config.spotifyClientID,
            "code_verifier": verifier
        ]
        request.httpBody = formEncode(body).data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard state == expectedState else { throw CancellationError() }
        try storeTokens(data: data, response: response)
        // A refresh of the previous sign-in may still be waiting for Spotify.
        cancelRefresh()
    }

    private func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func refreshAccessToken() async throws {
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task { try await performRefresh() }
        refreshTask = task
        defer { if refreshTask == task { refreshTask = nil } }
        try await task.value
    }

    private func performRefresh() async throws {
        try Task.checkCancellation()
        guard let refresh = storage.string(forKey: Keys.refreshToken) else {
            sessionEnded = true
            isAuthenticated = false
            throw AuthError.missingToken
        }
        if let refreshBlockedUntil, now() < refreshBlockedUntil {
            throw AuthError.unavailable
        }

        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": Config.spotifyClientID
        ]
        request.httpBody = formEncode(body).data(using: .utf8)
        // Everything waits for the token, so not the usual minute. Not much less either: Spotify
        // may have replaced the refresh token before an answer that's only slow, and asking again
        // with the old one signs out.
        request.timeoutInterval = 30

        let (data, response) = try await session.data(for: request)
        // Logged out (or signed in again) while this was in flight; don't bring the old session back.
        try Task.checkCancellation()
        guard storage.string(forKey: Keys.refreshToken) == refresh else { throw CancellationError() }
        if let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 401 {
            // The refresh token was revoked (e.g. the app's access was removed in Spotify's
            // settings) or has expired, so only signing in again helps.
            endSession()
            throw AuthError.missingToken
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 429 || http.statusCode >= 500 {
            failedRefreshes += 1
            // Told to try again at once, it still waits, or the player would ask every second.
            let asked = SpotifyAPI.retryDelay(from: http).flatMap { $0 > 0 ? $0 : nil }
            refreshBlockedUntil = now().addingTimeInterval(asked ?? Self.refreshDelay(afterFailures: failedRefreshes))
            throw AuthError.unavailable
        }
        try storeTokens(data: data, response: response, fallbackRefresh: refresh)
        isAuthenticated = true
    }

    /// How long to leave Spotify's sign-in service alone after it failed `count` times in a row
    /// without saying: 5 s, then longer, up to a minute.
    nonisolated static func refreshDelay(afterFailures count: Int) -> TimeInterval {
        min(60, 5 * pow(2, Double(max(0, min(count, 10) - 1))))
    }

    private func storeTokens(data: Data, response: URLResponse, fallbackRefresh: String? = nil) throws {
        guard let http = response as? HTTPURLResponse else { throw AuthError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            guard http.statusCode != 429, http.statusCode < 500 else { throw AuthError.unavailable }
            let reason = try? JSONDecoder().decode(TokenError.self, from: data).description
            throw AuthError.server(http.statusCode, reason)
        }
        refreshBlockedUntil = nil
        failedRefreshes = 0

        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        // The refresh token first, since Spotify may have replaced the old one, and the expiry
        // last, since it vouches for the access token saved before it.
        if let refresh = token.refreshToken ?? fallbackRefresh {
            guard storage.set(refresh, forKey: Keys.refreshToken) else { throw AuthError.keychain }
        }
        guard storage.set(token.accessToken, forKey: Keys.accessToken) else { throw AuthError.keychain }
        let expiresAt = now().timeIntervalSince1970 + Double(token.expiresIn)
        guard storage.set(String(expiresAt), forKey: Keys.expiresAt) else { throw AuthError.keychain }
        if let scope = token.scope {
            storage.set(scope, forKey: Keys.scope)
            applyGrantedScopes(scope)
        }
    }

    /// `scope` is the space-separated list Spotify granted; `nil` when none was saved.
    private func applyGrantedScopes(_ scope: String?) {
        let granted = Self.grantedScopes(scope)
        canControlPlayback = granted.contains("user-modify-playback-state")
        missingScopes = Self.missingScopes(granted: granted)
    }

    nonisolated static func grantedScopes(_ scope: String?) -> Set<String> {
        Set((scope ?? "").split(separator: " ").map(String.init))
    }

    nonisolated static func missingScopes(granted: Set<String>) -> Set<String> {
        Set(requiredScopes).subtracting(granted)
    }

    /// Unreserved characters only; `+`, `&` and `=` mean something in a form body.
    private static let formAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    private func formEncode(_ params: [String: String]) -> String {
        params
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: Self.formAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: Self.formAllowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
    }
}

enum AuthError: LocalizedError {
    case missingVerifier
    case missingToken
    case badResponse
    /// Spotify's sign-in service refused: the status, and why when it said.
    case server(Int, String?)
    /// Spotify's sign-in service is down or busy.
    case unavailable
    /// The tokens couldn't be saved, so the sign-in wouldn't last.
    case keychain

    var errorDescription: String? {
        switch self {
        case .missingVerifier: return "PKCE verifier missing"
        case .missingToken: return "Not signed in"
        case .badResponse: return "Invalid token response"
        case .server(let status, let reason):
            return "Spotify refused the sign-in: \(reason ?? "error \(status)")"
        case .unavailable: return "Spotify's sign-in service isn't answering. Try again in a moment."
        case .keychain: return "Couldn't save the Spotify sign-in on this device"
        }
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let expiresIn: Int
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }
}

/// The token endpoint's error body: `{"error": "invalid_grant", "error_description": "..."}`.
private struct TokenError: Decodable {
    let description: String

    enum CodingKeys: String, CodingKey {
        case description = "error_description"
    }
}

private final class AuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(macOS)
        return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        #else
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return window
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
        #endif
    }
}
