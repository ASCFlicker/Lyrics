import Foundation
@testable import Lyrics

/// A `SpotifyAPI` that talks to canned responses instead of Spotify, for unit tests.
///
///     let spotify = StubSpotify()
///     spotify.stub("GET", "me/playlists", fixture: "playlists_page")
///     let page: Page<SimplifiedPlaylist>? = try await spotify.api.get("me/playlists")
///     #expect(spotify.requests.first?.query["limit"] == "50")
///
/// Each instance has its own routes and log, so tests can run in parallel. A request with no
/// matching route gets a 404 with Spotify's error body.
final class StubSpotify: @unchecked Sendable {
    let api: SpotifyAPI
    /// For what talks to Spotify without `SpotifyAPI`, such as signing in.
    let session: URLSession
    let tokens = StubTokens()

    private let id = UUID().uuidString
    private let lock = NSLock()
    private var routes: [Route] = []
    private var recorded: [RecordedRequest] = []

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpAdditionalHeaders = [StubURLProtocol.stubHeader: id]
        session = URLSession(configuration: configuration)
        api = SpotifyAPI(session: session, tokens: tokens)
        StubURLProtocol.register(self, id: id)
    }

    deinit {
        StubURLProtocol.unregister(id: id)
    }

    // MARK: Routes

    /// Answers `method path` (relative to `https://api.spotify.com/v1/`, without the query)
    /// with `responses` in order; the last one repeats.
    func stub(_ method: String, _ path: String, _ responses: StubResponse...) {
        lock.withLock {
            routes.append(Route(method: method, path: path, responses: responses))
        }
    }

    /// Answers with a JSON fixture from `LyricsTests/Fixtures`.
    func stub(_ method: String, _ path: String, fixture: String, status: Int = 200) {
        stub(method, path, .init(status: status, body: Fixtures.data(fixture)))
    }

    /// Answers with a JSON string.
    func stub(_ method: String, _ path: String, json: String, status: Int = 200) {
        stub(method, path, .init(status: status, body: Data(json.utf8)))
    }

    /// Answers each request from what it asked, for requests sent at the same time, whose
    /// order isn't fixed.
    func stub(_ method: String, _ path: String, respond: @escaping @Sendable (RecordedRequest) -> StubResponse) {
        lock.withLock {
            routes.append(Route(method: method, path: path, responses: [], respond: respond))
        }
    }

    /// Every request sent so far, oldest first.
    var requests: [RecordedRequest] {
        lock.withLock { recorded }
    }

    func requests(_ method: String, _ path: String) -> [RecordedRequest] {
        requests.filter { $0.method == method && $0.path == path }
    }

    fileprivate func respond(to request: URLRequest) -> StubResponse {
        let record = RecordedRequest(request)
        return lock.withLock {
            recorded.append(record)
            guard let index = routes.lastIndex(where: { $0.method == record.method && $0.path == record.path }) else {
                return .error(404, message: "No stub for \(record.method) \(record.path)")
            }
            if let respond = routes[index].respond {
                return respond(record)
            }
            let response = routes[index].responses.count > 1
                ? routes[index].responses.removeFirst()
                : routes[index].responses[0]
            return response
        }
    }

    private struct Route {
        let method: String
        let path: String
        var responses: [StubResponse]
        var respond: (@Sendable (RecordedRequest) -> StubResponse)?
    }
}

struct StubResponse: Sendable {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body = Data()
    /// Set to fail the request before any response, as URLSession does.
    var failure: URLError.Code?

    static let noContent = StubResponse(status: 204)

    /// The request fails without a response. `.cancelled` is what URLSession throws when the
    /// task waiting for it is cancelled, as when a page closes mid-load.
    static func failure(_ code: URLError.Code) -> StubResponse {
        StubResponse(failure: code)
    }

    static func json(_ json: String, status: Int = 200) -> StubResponse {
        StubResponse(status: status, body: Data(json.utf8))
    }

    static func fixture(_ name: String) -> StubResponse {
        StubResponse(body: Fixtures.data(name))
    }

    /// Spotify's error body, with a player `reason` such as `NO_ACTIVE_DEVICE`.
    static func error(_ status: Int, message: String = "Error", reason: String? = nil) -> StubResponse {
        let reasonField = reason.map { #", "reason": "\#($0)""# } ?? ""
        return .json(#"{"error": {"status": \#(status), "message": "\#(message)"\#(reasonField)}}"#, status: status)
    }

    static func rateLimited(retryAfter seconds: Int, reason: String? = nil) -> StubResponse {
        var response = reason == nil ? StubResponse(status: 429) : error(429, reason: reason)
        response.headers = ["Retry-After": String(seconds)]
        return response
    }
}

/// A request as `StubSpotify` received it.
struct RecordedRequest: Sendable {
    let method: String
    let url: URL
    /// Relative to `https://api.spotify.com/v1/`, without the query.
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data?
    let timeout: TimeInterval

    init(_ request: URLRequest) {
        method = request.httpMethod ?? "GET"
        url = request.url!
        let base = SpotifyAPI.baseURL.path.hasSuffix("/") ? SpotifyAPI.baseURL.path : SpotifyAPI.baseURL.path + "/"
        path = url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : url.path
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        headers = request.allHTTPHeaderFields ?? [:]
        timeout = request.timeoutInterval
        body = request.httpBody ?? request.httpBodyStream.map(Self.read)
    }

    /// The body parsed as a JSON object.
    var json: [String: Any]? {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Hands out a fixed token and counts how often Spotify rejected it. It can also hold
/// requests before they're sent, so a test can act while they're in flight.
actor StubTokens: SpotifyAccessTokenProvider {
    private(set) var invalidated: [String] = []
    var token = "test-token"
    private var signIn = 0

    func switchAccount() { signIn += 1 }
    /// Set to make `credential` fail, as when nobody is signed in.
    var error: Error?
    /// While holding: how many more requests go through before the rest wait.
    private var passesLeft: Int?
    /// Requests waiting to be released, oldest first.
    private var held: [CheckedContinuation<Void, Never>] = []

    func credential() async throws -> (token: String, signIn: Int) {
        if let passes = passesLeft {
            if passes > 0 {
                passesLeft = passes - 1
            } else {
                await withCheckedContinuation { held.append($0) }
            }
        }
        // Read after a held request is released, so a test can make it fail meanwhile.
        if let error { throw error }
        return (token, signIn)
    }

    /// Lets the next `count` requests through, then holds the rest until they're released.
    func hold(after count: Int = 0) {
        passesLeft = count
    }

    /// How many requests are being held.
    var waiting: Int { held.count }

    /// Sends the newest held request on its way; the rest keep waiting.
    func releaseNewest() {
        held.popLast()?.resume()
    }

    /// Sends every held request on its way, oldest first, and stops holding.
    func releaseAll() {
        passesLeft = nil
        let released = held
        held = []
        released.forEach { $0.resume() }
    }

    func invalidate(_ token: String) async {
        invalidated.append(token)
    }

    func fail(with error: Error?) {
        self.error = error
    }
}

/// Routes each request to the `StubSpotify` named in its header.
final class StubURLProtocol: URLProtocol {
    static let stubHeader = "X-Stub-ID"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: WeakStub] = [:]

    private struct WeakStub {
        weak var stub: StubSpotify?
    }

    static func register(_ stub: StubSpotify, id: String) {
        lock.withLock { stubs[id] = WeakStub(stub: stub) }
    }

    static func unregister(id: String) {
        _ = lock.withLock { stubs.removeValue(forKey: id) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.stubHeader) ?? ""
        let stub = Self.lock.withLock { Self.stubs[id]?.stub }
        let response = stub?.respond(to: request) ?? .error(500, message: "StubSpotify was released")
        if let failure = response.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Waits until `condition` holds, checking every few milliseconds, for up to `timeout`.
/// Returns whether it ever did.
/// In a full run, over a thousand tests take turns on the main thread, which can keep one waiting for seconds.
@MainActor
func waitUntil(timeout: Duration = .seconds(15), _ condition: () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
