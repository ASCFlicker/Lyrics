import Foundation
import Observation

/// Whether songs are in the user's Liked Songs, for Now Playing's heart button.
///
/// Feature 2 (Library) adds `LibraryStore` with `isSaved(uri)` / `toggleSaved(uri)`. Until it
/// merges, this talks to the same generic library endpoints itself (`GET /me/library/contains`,
/// `PUT` and `DELETE /me/library`, which take Spotify URIs) through the API's transport, so no
/// endpoint names clash with feature 2's. Once `LibraryStore` is in, this should hand over to it.
@MainActor
@Observable
final class LikedTracks {
    static let shared = LikedTracks()

    /// Known answers by URI. Missing means not checked yet.
    private(set) var saved: [String: Bool] = [:]
    /// URIs with a save or remove still on its way to Spotify.
    private(set) var pending: Set<String> = []
    /// The last failure, for a short message; cleared on the next change.
    private(set) var errorMessage: String?

    private let api: SpotifyAPI
    /// Checks in flight, so asking twice sends one request.
    private var checking: Set<String> = []

    init(api: SpotifyAPI = .shared) {
        self.api = api
    }

    func isSaved(_ uri: String) -> Bool? {
        saved[uri]
    }

    /// Asks Spotify once per URI; later calls use the cached answer.
    func check(_ uri: String) async {
        guard saved[uri] == nil, !checking.contains(uri), Self.canSave(uri) else { return }
        checking.insert(uri)
        defer { checking.remove(uri) }
        do {
            let answer: [Bool]? = try await api.get("me/library/contains", query: [URLQueryItem(name: "uris", value: uri)])
            // A toggle may have answered while this was in flight.
            if saved[uri] == nil, let first = answer?.first {
                saved[uri] = first
            }
        } catch {
            // Leave it unknown; the button stays hidden rather than guessing.
        }
    }

    /// Saves or removes `uri`, showing the change at once and undoing it if Spotify refuses.
    func toggle(_ uri: String) async {
        guard let wasSaved = saved[uri], !pending.contains(uri) else { return }
        errorMessage = nil
        pending.insert(uri)
        saved[uri] = !wasSaved
        defer { pending.remove(uri) }
        do {
            try await api.send(wasSaved ? "DELETE" : "PUT", "me/library", query: [URLQueryItem(name: "uris", value: uri)])
        } catch {
            saved[uri] = wasSaved
            errorMessage = error.localizedDescription
        }
    }

    /// Forgets every answer, as after logging out.
    func reset() {
        saved = [:]
        errorMessage = nil
    }

    /// Local files can't be saved to the library.
    static func canSave(_ uri: String) -> Bool {
        uri.hasPrefix("spotify:track:") || uri.hasPrefix("spotify:episode:")
    }
}
