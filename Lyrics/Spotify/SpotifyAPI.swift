import Foundation

/// The Spotify Web API. Each feature adds its endpoints in its own `SpotifyAPI+<Feature>.swift`
/// extension on top of the transport at the bottom of this file (`get`, `send`, `nextPage`).
actor SpotifyAPI {
    static let shared = SpotifyAPI()

    /// Bound by the caller before hopping to the API actor. Every request in a
    /// multi-part edit must use credentials for the account that initiated it.
    @TaskLocal static var expectedSignIn: Int?

    static let baseURL = URL(string: "https://api.spotify.com/v1/")!

    private let session: URLSession
    private let tokens: any SpotifyAccessTokenProvider
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    /// Until when Spotify asked us to back off (a 429's Retry-After). Requests before then fail
    /// here, since sending them anyway would only extend the limit. Spotify's limit covers the
    /// whole app, so every request shares it.
    private var rateLimitedUntil = Date.distantPast
    /// The same for a used-up quota (a 429 with reason `QUOTA_EXCEEDED`), by endpoint family.
    /// Quotas count per group of endpoints and can last hours, so one that search used up
    /// shouldn't stop the player.
    private var quotaExceededUntil: [String: Date] = [:]

    /// Tests pass a stubbed session and token provider; the app uses the defaults.
    init(session: URLSession = .spotify, tokens: any SpotifyAccessTokenProvider = SpotifyAuthTokens()) {
        self.session = session
        self.tokens = tokens
    }

    func currentlyPlaying() async throws -> CurrentlyPlaying? {
        try await get("me/player/currently-playing")
    }

    func currentUser() async throws -> SpotifyUser? {
        try await get("me")
    }

    func devices() async throws -> [SpotifyDevice] {
        let response: DevicesResponse? = try await get("me/player/devices")
        return response?.devices ?? []
    }

    /// What's coming up next, in order.
    func queue() async throws -> QueueResponse {
        try await get("me/player/queue") ?? QueueResponse()
    }

    // MARK: Playback control (needs Premium and user-modify-playback-state)

    /// Resumes whatever was playing.
    func play() async throws {
        try await send("PUT", "me/player/play")
    }

    /// Starts something new: a context (album, playlist, artist, show) from `offset`, or a list
    /// of track or episode URIs. `deviceID` targets a device other than the active one.
    func play(
        contextURI: String? = nil,
        uris: [String]? = nil,
        offset: PlayOffset? = nil,
        positionMs: Int? = nil,
        deviceID: String? = nil
    ) async throws {
        let body = PlayRequest(contextURI: contextURI, uris: uris, offset: offset, positionMs: positionMs)
        try await send("PUT", "me/player/play", query: Self.deviceQuery(deviceID), json: body)
    }

    func pause() async throws {
        try await send("PUT", "me/player/pause")
    }

    func next() async throws {
        try await send("POST", "me/player/next")
    }

    func previous() async throws {
        try await send("POST", "me/player/previous")
    }

    func seek(to positionMs: Int) async throws {
        try await send("PUT", "me/player/seek", query: [URLQueryItem(name: "position_ms", value: String(max(0, positionMs)))])
    }

    func addToQueue(uri: String, deviceID: String? = nil) async throws {
        try await send("POST", "me/player/queue", query: [URLQueryItem(name: "uri", value: uri)] + Self.deviceQuery(deviceID))
    }

    func setShuffle(_ isOn: Bool, deviceID: String? = nil) async throws {
        try await send("PUT", "me/player/shuffle", query: [URLQueryItem(name: "state", value: isOn ? "true" : "false")] + Self.deviceQuery(deviceID))
    }

    private static func deviceQuery(_ deviceID: String?) -> [URLQueryItem] {
        deviceID.map { [URLQueryItem(name: "device_id", value: $0)] } ?? []
    }

    // MARK: Transport

    /// GETs a Web API path, such as `me/playlists`; `nil` for 204 / empty bodies.
    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T? {
        try decode(try await send("GET", path, query: query))
    }

    /// GETs an absolute URL Spotify handed back, such as a page's `next`.
    func get<T: Decodable>(url: URL) async throws -> T? {
        try decode(try await perform("GET", url: url, body: nil))
    }

    /// The page after `page`, or `nil` when it was the last one.
    func nextPage<Item>(after page: Page<Item>) async throws -> Page<Item>? {
        guard let next = page.nextURL else { return nil }
        return try await get(url: next)
    }

    /// Sends a request with a JSON body and returns the response body (empty for 204).
    @discardableResult
    func send<Body: Encodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Body) async throws -> Data {
        try await send(method, path, query: query, body: try encoder.encode(json))
    }

    /// Sends a request and returns the response body (empty for 204), mapping Spotify's errors.
    @discardableResult
    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        try await perform(method, url: Self.url(for: path, query: query), body: body)
    }

    /// `path` under the API's base URL, with `query` percent-encoded. Stricter than
    /// `URLComponents.queryItems`, which leaves `+` alone, and Spotify reads that as a space.
    static func url(for path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.percentEncodedQuery = query
                .map { item in
                    let name = item.name.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? item.name
                    let value = item.value.map { $0.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? $0 }
                    return value.map { "\(name)=\($0)" } ?? name
                }
                .joined(separator: "&")
        }
        return components.url!
    }

    /// Unreserved characters, plus `:` and `,` so URIs and type lists stay readable in logs.
    private static let queryAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:,"
    )

    private func decode<T: Decodable>(_ data: Data) throws -> T? {
        if data.isEmpty {
            return nil
        }
        return try decoder.decode(T.self, from: data)
    }

    /// Sends the request, once more with a fresh token if Spotify no longer takes the first
    /// (access revoked, or the clock was off when it was saved). A 401 means nothing was done,
    /// so repeating even a POST is safe.
    private func perform(_ method: String, url: URL, body: Data?) async throws -> Data {
        // The token is for Spotify alone, wherever a page says the next one is.
        guard url.scheme == "https", url.host() == Self.baseURL.host() else { throw SpotifyAPIError.badResponse }
        try checkLimits(for: url)
        let (token, signIn) = try await credential()
        if let expected = Self.expectedSignIn, expected != signIn { throw CancellationError() }
        // Another request can reach a limit while this one waits for its token.
        try checkLimits(for: url)
        let (data, http) = try await respond(to: method, url: url, body: body, token: token)
        guard http.statusCode == 401 else {
            return try result(data, http, url: url)
        }
        await tokens.invalidate(token)
        let (fresh, currentSignIn) = try await credential()
        // Never replay a command or library edit against a newly connected account.
        guard currentSignIn == signIn else { throw CancellationError() }
        try checkLimits(for: url)
        let (retried, response) = try await respond(to: method, url: url, body: body, token: fresh)
        // The fresh token is left alone, or a token Spotify keeps refusing would be refreshed
        // with every request.
        guard response.statusCode != 401 else { throw SpotifyAPIError.unauthorized }
        return try result(retried, response, url: url)
    }

    /// The token to send with. When its refresh times out or loses its connection, the request
    /// itself never went out, which that error alone wouldn't tell from a lost answer.
    private func credential() async throws -> (token: String, signIn: Int) {
        do {
            return try await tokens.credential()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw SpotifyPlayerService.wasNotCarriedOut(error) ? error : AuthError.unavailable
        }
    }

    /// Fails while Spotify has asked the app, or this kind of request, to wait.
    private func checkLimits(for url: URL) throws {
        let until = max(rateLimitedUntil, quotaExceededUntil[Self.family(of: url)] ?? .distantPast)
        guard Date() >= until else {
            throw SpotifyAPIError.rateLimited(seconds: Int(until.timeIntervalSinceNow.rounded(.up)))
        }
    }

    private func respond(to method: String, url: URL, body: Data?, token: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout(for: method, url: url))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method != "GET" {
            // Spotify rejects body-less PUT/POST without a Content-Length.
            request.httpBody = Data()
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyAPIError.badResponse
        }
        return (data, http)
    }

    /// `url`'s path under the API's base URL.
    private static func path(of url: URL) -> String {
        let base = baseURL.path.hasSuffix("/") ? baseURL.path : baseURL.path + "/"
        return url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : url.path
    }

    /// Which endpoints share a quota with `url`, as near as can be told, since Spotify doesn't
    /// say: `search`, `me/player`, `me/library`, `playlists` and so on.
    static func family(of url: URL) -> String {
        let parts = path(of: url).split(separator: "/")
        return parts.prefix(parts.first == "me" ? 2 : 1).joined(separator: "/")
    }

    /// How long to wait on a stalled connection. The player is asked every second, and what it
    /// shows waits for the answer, so a stalled request shouldn't hold it for URLSession's whole
    /// minute. A request that changes something may have been carried out before it timed out,
    /// so only the player settings, which are safe to send twice, get a short wait.
    static func timeout(for method: String, url: URL) -> TimeInterval {
        let path = path(of: url)
        switch method {
        case "GET": return path == "me" || path.hasPrefix("me/player") ? 10 : 20
        case "PUT": return path.hasPrefix("me/player") ? 15 : 30
        default: return 30
        }
    }

    /// Reject invalid delays before adding to a date or converting to whole seconds.
    nonisolated static func retryDelay(from response: HTTPURLResponse) -> TimeInterval? {
        guard let header = response.value(forHTTPHeaderField: "Retry-After"),
              let wait = TimeInterval(header), wait >= 0, wait <= Date.distantFuture.timeIntervalSince1970
        else { return nil }
        return wait
    }

    private func result(_ data: Data, _ http: HTTPURLResponse, url: URL) throws -> Data {
        if http.statusCode == 429 {
            let wait = Self.retryDelay(from: http) ?? 5
            let until = Date().addingTimeInterval(wait)
            let reason = (try? decoder.decode(SpotifyErrorResponse.self, from: data))?.error.reason
            // Never sooner than an earlier answer asked for.
            if reason == "QUOTA_EXCEEDED" {
                let family = Self.family(of: url)
                quotaExceededUntil[family] = max(quotaExceededUntil[family] ?? .distantPast, until)
            } else {
                rateLimitedUntil = max(rateLimitedUntil, until)
            }
            throw SpotifyAPIError.rateLimited(seconds: Int(wait.rounded(.up)))
        }

        guard (200..<300).contains(http.statusCode) else {
            let body = (try? decoder.decode(SpotifyErrorResponse.self, from: data))?.error
            switch body?.reason {
            case "PREMIUM_REQUIRED":
                throw SpotifyAPIError.premiumRequired
            case "NO_ACTIVE_DEVICE":
                throw SpotifyAPIError.noActiveDevice
            default:
                // Spotify sometimes says "no active device" only in the message.
                if http.statusCode == 404, body?.message.localizedCaseInsensitiveContains("no active device") == true {
                    throw SpotifyAPIError.noActiveDevice
                }
                let message = body?.message ?? String(data: data, encoding: .utf8) ?? ""
                throw SpotifyAPIError.server(http.statusCode, message)
            }
        }

        return data
    }
}

/// Where to start in a context passed to `play(contextURI:…)`.
enum PlayOffset: Equatable, Encodable {
    /// Zero-based position in the context.
    case position(Int)
    /// A track or episode URI in the context.
    case uri(String)

    private enum CodingKeys: String, CodingKey {
        case position, uri
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .position(let position): try container.encode(position, forKey: .position)
        case .uri(let uri): try container.encode(uri, forKey: .uri)
        }
    }
}

private struct PlayRequest: Encodable {
    let contextURI: String?
    let uris: [String]?
    let offset: PlayOffset?
    let positionMs: Int?

    enum CodingKeys: String, CodingKey {
        case contextURI = "context_uri"
        case uris, offset
        case positionMs = "position_ms"
    }

    // Leaves out the fields that aren't set, since Spotify rejects `null`s here.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(contextURI, forKey: .contextURI)
        try container.encodeIfPresent(uris, forKey: .uris)
        try container.encodeIfPresent(offset, forKey: .offset)
        try container.encodeIfPresent(positionMs, forKey: .positionMs)
    }
}

/// Hands `SpotifyAPI` an access token. The app's is `SpotifyAuthTokens`; tests stub it.
protocol SpotifyAccessTokenProvider: Sendable {
    func credential() async throws -> (token: String, signIn: Int)
    /// Spotify rejected `token`, so the next request should get a fresh one.
    func invalidate(_ token: String) async
}

/// Tokens from the signed-in Spotify account.
struct SpotifyAuthTokens: SpotifyAccessTokenProvider {
    @MainActor
    func credential() async throws -> (token: String, signIn: Int) {
        let auth = SpotifyAuthService.shared
        guard let signIn = auth.currentSignIn else { throw CancellationError() }
        let token: String
        do {
            token = try await auth.validAccessToken()
        } catch {
            guard signIn == auth.currentSignIn else { throw CancellationError() }
            throw error
        }
        guard signIn == auth.currentSignIn else { throw CancellationError() }
        return (token, signIn)
    }

    func invalidate(_ token: String) async {
        await SpotifyAuthService.shared.invalidateAccessToken(token)
    }
}

enum SpotifyAPIError: LocalizedError, Equatable {
    case badResponse
    case unauthorized
    case server(Int, String)
    case premiumRequired
    case noActiveDevice
    case rateLimited(seconds: Int)

    var errorDescription: String? {
        switch self {
        case .badResponse: return "Bad Spotify response"
        case .unauthorized: return "Spotify session expired"
        case .server(let code, let body): return "Spotify error \(code): \(body)"
        case .premiumRequired: return "Playback control needs Spotify Premium"
        case .noActiveDevice: return "Open Spotify on a device first"
        case .rateLimited(let seconds): return "\(Self.rateLimitedPrefix); trying again in \(Self.wait(seconds: seconds))"
        }
    }

    /// How the rate limit message starts, whatever the wait.
    static let rateLimitedPrefix = "Spotify asked the app to slow down"

    /// "45 s", "12 min", or "about 11 hours": a used-up quota can take that long.
    static func wait(seconds: Int) -> String {
        switch seconds {
        case ..<120: "\(max(1, seconds)) s"
        case ..<7200: "\(Int((Double(seconds) / 60).rounded(.up))) min"
        default: "about \(Int((Double(seconds) / 3600).rounded())) hours"
        }
    }
}

/// Spotify Web API error body: `{"error": {"status": 403, "message": "...", "reason": "..."}}`.
private struct SpotifyErrorResponse: Decodable {
    struct Body: Decodable {
        let message: String
        /// Set for player errors, e.g. `PREMIUM_REQUIRED`, `NO_ACTIVE_DEVICE`.
        let reason: String?
    }

    let error: Body
}
