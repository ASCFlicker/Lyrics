import Foundation
import Observation

/// Whether songs are in the user's Liked Songs, for Now Playing's heart button.
///
/// The app's one goes through `LibraryStore`, so the heart and the Library share answers and a
/// change reaches Liked Songs. Without a store (tests), it asks the same generic library
/// endpoints itself (`GET /me/library/contains`, `PUT` and `DELETE /me/library`).
@MainActor
@Observable
final class LikedTracks {
    static let shared = LikedTracks(store: .shared)

    /// Known answers by URI. Missing means not checked yet.
    private(set) var saved: [String: Bool] = [:]
    /// URIs with a save or remove still on its way to Spotify.
    private(set) var pending: Set<String> = []
    /// The last failure, for a short message; cleared on the next change or after a few seconds.
    private(set) var errorMessage: String?

    private let api: SpotifyAPI
    private let store: LibraryStore?
    /// Checks in flight, so asking twice sends one request.
    private var checking: Set<String> = []
    @ObservationIgnored private let errorTimer = MessageTimer()

    init(api: SpotifyAPI = .shared, store: LibraryStore? = nil) {
        self.api = api
        self.store = store
    }

    func isSaved(_ uri: String) -> Bool? {
        store?.savedState(for: uri) ?? saved[uri]
    }

    /// Whether the heart still needs Spotify's answer for `uri`: until it comes, and again if the
    /// store forgets it (signing in again clears it, and it keeps only the newest answers).
    func needsCheck(_ uri: String) -> Bool {
        Self.canSave(uri) && isSaved(uri) == nil
    }

    /// Asks until the answer comes, a while apart, so one failed request doesn't grey out the
    /// heart for the whole song. Ends when the song changes (the caller's task is cancelled) or
    /// when asking again won't help: this sign-in isn't allowed to know.
    func checkUntilKnown(_ uri: String, waits: [Duration] = [.seconds(5), .seconds(15), .seconds(60)]) async {
        var tries = 0
        while needsCheck(uri), !Task.isCancelled {
            if let error = await check(uri), !Self.isWorthAskingAgain(after: error) { return }
            guard needsCheck(uri) else { return }
            try? await Task.sleep(for: waits[min(tries, waits.count - 1)])
            tries += 1
        }
    }

    nonisolated static func isWorthAskingAgain(after error: Error) -> Bool {
        switch error as? SpotifyAPIError {
        case .unauthorized, .server(403, _): false
        default: true
        }
    }

    /// Asks Spotify once per URI; later calls use the cached answer. Returns what went wrong.
    @discardableResult
    func check(_ uri: String) async -> Error? {
        guard Self.canSave(uri), !checking.contains(uri) else { return nil }
        if let store {
            guard store.savedState(for: uri) == nil else { return nil }
            checking.insert(uri)
            defer { checking.remove(uri) }
            do {
                try await store.refresh([uri])
                return nil
            } catch {
                return error
            }
        }
        guard saved[uri] == nil else { return nil }
        checking.insert(uri)
        defer { checking.remove(uri) }
        do {
            let answer: [Bool]? = try await api.get("me/library/contains", query: [URLQueryItem(name: "uris", value: uri)])
            // A toggle may have answered while this was in flight.
            if saved[uri] == nil, let first = answer?.first {
                saved[uri] = first
            }
            return nil
        } catch {
            // Leave it unknown; the button stays greyed out rather than guessing.
            return error
        }
    }

    /// Saves or removes `uri`, showing the change at once and undoing it if Spotify refuses.
    func toggle(_ uri: String) async {
        guard let wasSaved = isSaved(uri), !pending.contains(uri) else { return }
        errorMessage = nil
        pending.insert(uri)
        defer { pending.remove(uri) }
        if let store {
            do {
                try await store.setSaved(!wasSaved, uris: [uri])
            } catch where error.isCancellation {
                // Signed out meanwhile.
            } catch {
                show(error: error.localizedDescription)
            }
            return
        }
        saved[uri] = !wasSaved
        do {
            try await api.send(wasSaved ? "DELETE" : "PUT", "me/library", query: [URLQueryItem(name: "uris", value: uri)])
        } catch {
            saved[uri] = wasSaved
            show(error: error.localizedDescription)
        }
    }

    private func show(error message: String) {
        errorMessage = message
        errorTimer.shown(message) { [weak self] in self?.errorMessage = nil }
    }

    /// Forgets every answer, as after logging out.
    func reset() {
        saved = [:]
        errorMessage = nil
    }

    /// Local files can't be saved to the library.
    nonisolated static func canSave(_ uri: String) -> Bool {
        uri.hasPrefix("spotify:track:") || uri.hasPrefix("spotify:episode:")
    }
}
