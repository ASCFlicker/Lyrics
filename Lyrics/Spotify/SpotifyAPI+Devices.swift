import Foundation

/// Spotify Connect: the account's devices, and moving playback between them.
extension SpotifyAPI {
    /// The devices Spotify currently sees for the account (`user-read-playback-state`).
    func connectDevices() async throws -> [ConnectDevice] {
        let response: ConnectDevicesResponse? = try await get("me/player/devices")
        return response?.devices ?? []
    }

    /// Moves playback to `deviceID` (`PUT /me/player`). With `play` false, playback keeps its
    /// state (playing stays playing, paused stays paused); with `play` true it starts there.
    func transferPlayback(to deviceID: String, play: Bool) async throws {
        try await send("PUT", "me/player", json: TransferPlaybackRequest(deviceIDs: [deviceID], play: play))
    }
}

private struct TransferPlaybackRequest: Encodable {
    let deviceIDs: [String]
    let play: Bool

    enum CodingKeys: String, CodingKey {
        case deviceIDs = "device_ids"
        case play
    }
}
