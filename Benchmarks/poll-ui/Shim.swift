// Stands in for the parts of the app the player's files name but these polls never use.
import Foundation

struct KeptLine: Equatable {}

@MainActor
final class DevicePickerPresenter: DeviceChooser {
    func chooseDevice(from store: DeviceStore) async -> ConnectDevice? { nil }
}

/// Keeps `SpotifyAuthService.shared` out of the keychain should anything reach for it.
enum LyricsApp {
    static let isHostingTests = true
}

enum Config {
    static let isConfigured = false
    static let spotifyClientID = "benchmark"
    static let spotifyRedirectURI = URL(string: "benchmark://callback")!
}

enum LikedTracks {
    static func canSave(_ uri: String) -> Bool { uri.hasPrefix("spotify:track:") || uri.hasPrefix("spotify:episode:") }
}
