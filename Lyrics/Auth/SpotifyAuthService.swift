import AuthenticationServices
import Foundation
import UIKit

@MainActor
final class SpotifyAuthService: NSObject, ObservableObject {
    static let shared = SpotifyAuthService()

    @Published private(set) var isAuthenticated = false
    @Published private(set) var isAuthenticating = false
    @Published var lastError: String?
    /// False for sessions signed in before playback control was added; signing in again grants it.
    @Published private(set) var canControlPlayback = false

    private var codeVerifier: String?
    private var authSession: ASWebAuthenticationSession?
    private var presentationContext: AuthPresentationContext?

    private let scopes = [
        "user-read-currently-playing",
        "user-read-playback-state",
        "user-modify-playback-state"
    ].joined(separator: " ")

    private enum Keys {
        static let accessToken = "access_token"
        static let refreshToken = "refresh_token"
        static let expiresAt = "expires_at"
        static let scope = "scope"
    }

    override init() {
        super.init()
        isAuthenticated = KeychainStore.string(forKey: Keys.accessToken) != nil
        canControlPlayback = Self.grantsPlaybackControl(KeychainStore.string(forKey: Keys.scope))
        #if DEBUG
        if DemoSong.isActive {
            // The demo's controls act on its local clock, so no Spotify scope is needed.
            canControlPlayback = true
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
                self.isAuthenticating = false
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
        session.start()
    }

    func logout() {
        KeychainStore.clearAll()
        isAuthenticated = false
        canControlPlayback = false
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

    private func handleCallback(_ url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            lastError = "Invalid callback URL"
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
            isAuthenticated = true
        } catch {
            lastError = error.localizedDescription
            isAuthenticated = false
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
        KeychainStore.set(token.accessToken, forKey: Keys.accessToken)
        if let refresh = token.refreshToken ?? fallbackRefresh {
            KeychainStore.set(refresh, forKey: Keys.refreshToken)
        }
        let expiresAt = Date().timeIntervalSince1970 + Double(token.expiresIn)
        KeychainStore.set(String(expiresAt), forKey: Keys.expiresAt)
        if let scope = token.scope {
            KeychainStore.set(scope, forKey: Keys.scope)
            canControlPlayback = Self.grantsPlaybackControl(scope)
        }
    }

    private static func grantsPlaybackControl(_ scope: String?) -> Bool {
        scope?.split(separator: " ").contains("user-modify-playback-state") ?? false
    }

    private func formEncode(_ params: [String: String]) -> String {
        params
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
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

    var errorDescription: String? {
        switch self {
        case .missingVerifier: return "PKCE verifier missing"
        case .missingToken: return "Not signed in"
        case .badResponse: return "Invalid token response"
        case .server(let message): return message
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
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return window
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
    }
}
