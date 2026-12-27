import Combine
import Foundation

/// A playlist this app created, or whose name, description or visibility it changed.
enum PlaylistUpdate: Equatable {
    case created(SimplifiedPlaylist)
    case changed(SimplifiedPlaylist)
}

/// Shared playlist state: who the signed-in user is (to tell which playlists they can edit),
/// and creating playlists and adding songs to them. The playlist page, the "Add to Playlist"
/// sheet and the "New Playlist" button all go through `PlaylistService.shared`.
@MainActor
final class PlaylistService: ObservableObject {
    static let shared = PlaylistService()

    /// Bumped whenever this app changes a playlist's songs, so an open playlist page can reload.
    @Published private(set) var changes: [String: Int] = [:]
    /// The playlists' snapshot IDs after songs were last added to them here.
    private(set) var addedSnapshots: [String: String] = [:]
    /// Playlists created and changed in this app, so the Library can show them straight away.
    let updates = PassthroughSubject<PlaylistUpdate, Never>()

    let api: SpotifyAPI
    /// `-DemoSong` launches use made-up playlists (`LibraryDemo`) and leave the account alone.
    private let isDemo: Bool
    private let signInGeneration: @MainActor () -> Int?
    var currentSignIn: Int? { isDemo ? 0 : signInGeneration() }
    private var cachedUserID: (id: String, generation: Int)?
    /// The `/me` request on its way, and the sign-in it was asked for.
    private var userIDTask: (task: Task<String?, Never>, generation: Int)?

    private struct OpenPage {
        weak var model: PlaylistPageModel?
        let signIn: Int?
    }

    private var openPages: [String: OpenPage] = [:]

    init(
        api: SpotifyAPI = .shared,
        signInGeneration: @escaping @MainActor () -> Int? = { SpotifyAuthService.shared.currentSignIn },
        isDemo: Bool? = nil
    ) {
        self.api = api
        self.signInGeneration = signInGeneration
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
    }

    func reset() {
        userIDTask?.task.cancel()
        userIDTask = nil
        cachedUserID = nil
        openPages = [:]
        addedSnapshots = [:]
        changes = [:]
    }

    /// The signed-in user's ID, where it has been asked for already.
    var knownUserID: String? {
        #if DEBUG
        if isDemo { return LibraryDemo.userID }
        #endif
        guard let cachedUserID, cachedUserID.generation == currentSignIn else { return nil }
        return cachedUserID.id
    }

    /// The signed-in user's ID, fetched once per sign-in; `nil` when Spotify won't say.
    func currentUserID() async -> String? {
        if let knownUserID { return knownUserID }
        guard let generation = currentSignIn else { return nil }
        // Concurrent callers (a page and a sheet opening together) share one request, if it
        // was asked for this sign-in: one from before may answer for the account before.
        if let userIDTask, userIDTask.generation == generation {
            let id = await userIDTask.task.value
            return generation == currentSignIn ? id : nil
        }
        let task = Task { [api] in try? await api.currentUser()?.id }
        userIDTask = (task, generation)
        let id = await task.value
        if userIDTask?.task == task {
            userIDTask = nil
        }
        guard generation == currentSignIn else { return nil }
        if let id {
            cachedUserID = (id, generation)
        }
        return id
    }

    /// A page of the user's playlists, as Spotify lists them.
    func playlists(offset: Int) async throws -> Page<SimplifiedPlaylist>? {
        #if DEBUG
        if isDemo { return LibraryDemo.playlists }
        #endif
        return try await api.playlistsOfCurrentUser(offset: offset)
    }

    func edit<Result>(_ request: @MainActor () async throws -> Result) async throws -> Result {
        guard let signIn = currentSignIn else { throw CancellationError() }
        do {
            let result = try await SpotifyAPI.$expectedSignIn.withValue(signIn, operation: request)
            guard signIn == currentSignIn else { throw CancellationError() }
            return result
        } catch {
            guard signIn == currentSignIn else { throw CancellationError() }
            throw error
        }
    }

    func create(name: String, description: String?, isPublic: Bool) async throws -> SimplifiedPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = PlaylistDetailsChange(
            name: trimmed.isEmpty ? "New Playlist" : trimmed,
            description: description?.isEmpty == false ? description : nil,
            isPublic: isPublic
        )
        let playlist = try await edit { try await create(details) }
        updates.send(.created(playlist))
        return playlist
    }

    private func create(_ details: PlaylistDetailsChange) async throws -> SimplifiedPlaylist {
        #if DEBUG
        if isDemo { return try LibraryDemo.createPlaylist(details) }
        #endif
        return try await api.createPlaylist(details)
    }

    func add(uris: [String], to playlistID: String) async throws {
        // The demo has no Spotify to tell.
        if !isDemo {
            let snapshot = try await edit { try await api.addToPlaylist(id: playlistID, uris: uris) }
            addedSnapshots[playlistID] = snapshot
        }
        noteChange(to: playlistID)
    }

    /// What a playlist's page shows. A page of the same playlist that's open already (the Library
    /// and Search can each have one), or that was closed with edits still on their way, shares
    /// its model, so an edit made in one shows in both.
    func page(for id: String) -> PlaylistPageModel {
        openPages = openPages.filter { $0.value.model != nil }
        let signIn = currentSignIn
        if let open = openPages[id], open.signIn == signIn, let model = open.model,
           model.state.value != nil || model.state.isLoading {
            return model
        }
        let model = PlaylistPageModel(id: id, service: self, isDemo: isDemo)
        openPages[id] = OpenPage(model: model, signIn: signIn)
        return model
    }

    func noteChange(to playlistID: String) {
        changes[playlistID, default: 0] += 1
    }

    /// The playlist page renamed `playlist`, or changed its description or visibility.
    func noteDetailsChange(of playlist: SimplifiedPlaylist) {
        updates.send(.changed(playlist))
    }
}
