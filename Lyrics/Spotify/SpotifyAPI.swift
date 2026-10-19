import Foundation

actor SpotifyAPI {
    static let shared = SpotifyAPI()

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

    /// Songs coming up next, in order.
    func queue() async throws -> [Track] {
        let response: QueueResponse? = try await get("me/player/queue")
        return response?.queue ?? []
    }

    // MARK: Playback control (needs Premium and user-modify-playback-state)

    func play() async throws {
        _ = try await send("PUT", "me/player/play")
    }

    func pause() async throws {
        _ = try await send("PUT", "me/player/pause")
    }

    func next() async throws {
        _ = try await send("POST", "me/player/next")
    }

    func previous() async throws {
        _ = try await send("POST", "me/player/previous")
    }

    func seek(to positionMs: Int) async throws {
        _ = try await send("PUT", "me/player/seek?position_ms=\(max(0, positionMs))")
    }

    // MARK: Transport

    /// GET a Web API path; `nil` for 204 / empty bodies.
    private func get<T: Decodable>(_ path: String) async throws -> T? {
        let data = try await send("GET", path)
        if data.isEmpty {
            return nil
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Sends a request and returns the body (empty for 204), mapping Spotify's error bodies.
    private func send(_ method: String, _ path: String) async throws -> Data {
        let token = try await SpotifyAuthService.shared.validAccessToken()
        var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/\(path)")!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if method != "GET" {
            // Spotify rejects body-less PUT/POST without a Content-Length.
            request.httpBody = Data()
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyAPIError.badResponse
        }

        if http.statusCode == 401 {
            // Force refresh path on next call
            throw SpotifyAPIError.unauthorized
        }

        guard (200..<300).contains(http.statusCode) else {
            let body = (try? JSONDecoder().decode(SpotifyErrorResponse.self, from: data))?.error
            switch body?.reason {
            case "PREMIUM_REQUIRED":
                throw SpotifyAPIError.premiumRequired
            case "NO_ACTIVE_DEVICE":
                throw SpotifyAPIError.noActiveDevice
            default:
                let message = body?.message ?? String(data: data, encoding: .utf8) ?? ""
                throw SpotifyAPIError.server(http.statusCode, message)
            }
        }

        return data
    }
}

enum SpotifyAPIError: LocalizedError {
    case badResponse
    case unauthorized
    case server(Int, String)
    case premiumRequired
    case noActiveDevice

    var errorDescription: String? {
        switch self {
        case .badResponse: return "Bad Spotify response"
        case .unauthorized: return "Spotify session expired"
        case .server(let code, let body): return "Spotify error \(code): \(body)"
        case .premiumRequired: return "Playback control needs Spotify Premium"
        case .noActiveDevice: return "Open Spotify on a device first"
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
