import Foundation

/// Shared playlist state: who the signed-in user is (to tell which playlists they can edit),
/// and creating playlists and adding songs to them. The playlist page, the "Add to Playlist"
/// sheet and the "New Playlist" button all go through `PlaylistService.shared`.
@MainActor
final class PlaylistService: ObservableObject {
    static let shared = PlaylistService()

    /// Bumped whenever this app changes a playlist's songs, so an open playlist page can reload.
    @Published private(set) var changes: [String: Int] = [:]

    let api: SpotifyAPI
    private let signInGeneration: @MainActor () -> Int
    private var cachedUserID: (id: String, generation: Int)?
    private var userIDTask: Task<String?, Never>?

    init(
        api: SpotifyAPI = .shared,
        signInGeneration: @escaping @MainActor () -> Int = { SpotifyAuthService.shared.signInGeneration }
    ) {
        self.api = api
        self.signInGeneration = signInGeneration
    }

    /// The signed-in user's ID, fetched once per sign-in; `nil` when Spotify won't say.
    func currentUserID() async -> String? {
        let generation = signInGeneration()
        if let cachedUserID, cachedUserID.generation == generation {
            return cachedUserID.id
        }
        // Concurrent callers (a page and a sheet opening together) share one request.
        if let userIDTask {
            return await userIDTask.value
        }
        let task = Task { [api] in try? await api.currentUser()?.id }
        userIDTask = task
        let id = await task.value
        userIDTask = nil
        if let id, generation == signInGeneration() {
            cachedUserID = (id, generation)
        }
        return id
    }

    func create(name: String, description: String?, isPublic: Bool) async throws -> SimplifiedPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await api.createPlaylist(PlaylistDetailsChange(
            name: trimmed.isEmpty ? "New Playlist" : trimmed,
            description: description?.isEmpty == false ? description : nil,
            isPublic: isPublic
        ))
    }

    func add(uris: [String], to playlistID: String) async throws {
        try await api.addToPlaylist(id: playlistID, uris: uris)
        noteChange(to: playlistID)
    }

    func noteChange(to playlistID: String) {
        changes[playlistID, default: 0] += 1
    }
}
