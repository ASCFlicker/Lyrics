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

    private var codeVerifier: String?
    /// The `state` sent with the sign-in; the callback must bring it back unchanged.
    private var expectedState: String?
    private var authSession: ASWebAuthenticationSession?
    private var presentationContext: AuthPresentationContext?
    /// The refresh in flight, shared by everyone who needs a token meanwhile, so the refresh
    /// token isn't spent twice.
    private var refreshTask: Task<Void, Error>?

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

    override init() {
        super.init()
        isAuthenticated = KeychainStore.string(forKey: Keys.accessToken) != nil
        applyGrantedScopes(KeychainStore.string(forKey: Keys.scope))
        #if DEBUG
        if DemoSong.isActive {
            // The demo's controls act on its local clock, so no Spotify scope is needed.
            canControlPlayback = true
            missingScopes = []
        }
        #endif
    }

    func login() {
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
            isAuthenticating = false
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
                guard let self else { return }
                // Not until the token exchange is done, so the button can't start a second sign-in.
                defer { self.isAuthenticating = false }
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
            isAuthenticating = false
            lastError = "Couldn't open the Spotify sign-in page"
        }
    }

    func logout() {
        KeychainStore.clearAll()
        isAuthenticated = false
        canControlPlayback = false
        missingScopes = []
        lastError = nil
    }

    func validAccessToken() async throws -> String {
        if let token = KeychainStore.string(forKey: Keys.accessToken),
           let expiresRaw = KeychainStore.string(forKey: Keys.expiresAt),
           let expiresAt = TimeInterval(expiresRaw),
           Date().timeIntervalSince1970 < expiresAt - 60 {
            return token
        }
        try await refreshAccessToken()
        guard let token = KeychainStore.string(forKey: Keys.accessToken) else {
            throw AuthError.missingToken
        }
        return token
    }

    /// Marks `token` expired after Spotify rejected it, so the next call refreshes it.
    func invalidateAccessToken(_ token: String) {
        guard KeychainStore.string(forKey: Keys.accessToken) == token else { return }
        KeychainStore.delete(forKey: Keys.expiresAt)
    }

    private func handleCallback(_ url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            lastError = "Invalid callback URL"
            return
        }
        let state = components.queryItems?.first(where: { $0.name == "state" })?.value
        guard state != nil, state == expectedState else {
            lastError = "Sign-in response didn't match the request; try again"
            return
        }
        if let error = components.queryItems?.first(where: { $0.name == "error" })?.value {
            lastError = error
            return
        }
        guard let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            lastError = "Authorization code missing"
            return
        }
        do {
            try await exchangeCode(code)
            signInGeneration += 1
            isAuthenticated = true
        } catch {
            lastError = error.localizedDescription
            // Signing in again to add playback control keeps the session that's still saved.
            isAuthenticated = KeychainStore.string(forKey: Keys.accessToken) != nil
        }
    }

    private func exchangeCode(_ code: String) async throws {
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

        let (data, response) = try await URLSession.shared.data(for: request)
        try storeTokens(data: data, response: response)
    }

    private func refreshAccessToken() async throws {
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task { try await performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh() async throws {
        guard let refresh = KeychainStore.string(forKey: Keys.refreshToken) else {
            isAuthenticated = false
            throw AuthError.missingToken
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

        let (data, response) = try await URLSession.shared.data(for: request)
        // Logged out (or signed in again) while this was in flight; don't bring the old session back.
        guard KeychainStore.string(forKey: Keys.refreshToken) == refresh else {
            throw AuthError.missingToken
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 401 {
            // The refresh token was revoked (e.g. the app's access was removed in Spotify's
            // settings) or has expired, so only signing in again helps.
            logout()
            lastError = "Spotify ended the session. Connect again to continue."
            throw AuthError.missingToken
        }
        try storeTokens(data: data, response: response, fallbackRefresh: refresh)
        isAuthenticated = true
    }

    private func storeTokens(data: Data, response: URLResponse, fallbackRefresh: String? = nil) throws {
        guard let http = response as? HTTPURLResponse else { throw AuthError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Token request failed"
            throw AuthError.server(message)
        }

        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        // The refresh token first, since Spotify may have replaced the old one, and the expiry
        // last, since it vouches for the access token saved before it.
        if let refresh = token.refreshToken ?? fallbackRefresh {
            guard KeychainStore.set(refresh, forKey: Keys.refreshToken) else { throw AuthError.keychain }
        }
        guard KeychainStore.set(token.accessToken, forKey: Keys.accessToken) else { throw AuthError.keychain }
        let expiresAt = Date().timeIntervalSince1970 + Double(token.expiresIn)
        guard KeychainStore.set(String(expiresAt), forKey: Keys.expiresAt) else { throw AuthError.keychain }
        if let scope = token.scope {
            KeychainStore.set(scope, forKey: Keys.scope)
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
    case server(String)
    /// The tokens couldn't be saved, so the sign-in wouldn't last.
    case keychain

    var errorDescription: String? {
        switch self {
        case .missingVerifier: return "PKCE verifier missing"
        case .missingToken: return "Not signed in"
        case .badResponse: return "Invalid token response"
        case .server(let message): return message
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
