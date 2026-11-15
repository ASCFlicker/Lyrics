import Foundation

/// Endpoints for the queue and player controls (feature 5).
extension SpotifyAPI {
    /// `GET /me/player`: the song, device, context, shuffle and repeat; `nil` when nothing is
    /// playing anywhere (204).
    func playbackState() async throws -> PlaybackState? {
        try await get("me/player")
    }

    /// `PUT /me/player/repeat` with `off`, `context` or `track`.
    func setRepeat(_ mode: RepeatMode, deviceID: String? = nil) async throws {
        var query = [URLQueryItem(name: "state", value: mode.rawValue)]
        if let deviceID {
            query.append(URLQueryItem(name: "device_id", value: deviceID))
        }
        try await send("PUT", "me/player/repeat", query: query)
    }

    /// `PUT /me/player/volume`, 0 to 100.
    func setVolume(_ percent: Int, deviceID: String? = nil) async throws {
        var query = [URLQueryItem(name: "volume_percent", value: String(min(100, max(0, percent))))]
        if let deviceID {
            query.append(URLQueryItem(name: "device_id", value: deviceID))
        }
        try await send("PUT", "me/player/volume", query: query)
    }
}
