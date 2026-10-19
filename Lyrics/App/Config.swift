import Foundation

enum Config {
    static var spotifyClientID: String {
        value(for: "SpotifyClientID") ?? "YOUR_SPOTIFY_CLIENT_ID"
    }

    static var spotifyRedirectURI: URL {
        let raw = value(for: "SpotifyRedirectURI") ?? "lyrics://spotify-callback"
        return URL(string: raw)!
    }

    static var isConfigured: Bool {
        let id = spotifyClientID
        return !id.isEmpty && id != "YOUR_SPOTIFY_CLIENT_ID"
    }

    private static func value(for key: String) -> String? {
        guard
            let url = Bundle.main.url(forResource: "Config", withExtension: "plist"),
            let data = try? Data(contentsOf: url),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return nil
        }
        return plist[key] as? String
    }
}
