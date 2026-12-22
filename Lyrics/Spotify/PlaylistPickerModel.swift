import Combine
import Foundation

/// The playlists a song can be added to, for the "Add to Playlist" sheet: the user's own and
/// collaborative ones, in the order Spotify lists them (most recently created or added first).
/// Loads pages of `GET /me/playlists` until a screenful is found, then more as the list scrolls.
@MainActor
final class PlaylistPickerModel: ObservableObject {
    @Published private(set) var state = LoadState<Void>.idle
    @Published private(set) var playlists: [SimplifiedPlaylist] = []
    @Published private(set) var isLoadingMore = false
    /// Later playlists failed to load, so the list stops short of its end until it's tried again.
    @Published private(set) var loadingMoreFailed = false

    private let service: PlaylistService
    private var userID: String?
    private var nextOffset = 0
    private var hasMorePages = true

    /// Keeps loading pages until at least this many playlists are found or none are left.
    static let screenful = 20
    /// Without the user's ID, their own playlists can't be told from the ones they only follow.
    static let unknownUserMessage = "Spotify didn't say which playlists are yours. Check your connection and try again."

    private var newPlaylists: AnyCancellable?

    init(service: PlaylistService? = nil) {
        self.service = service ?? .shared
        newPlaylists = self.service.updates.sink { [weak self] update in
            if case .created(let playlist) = update { self?.insert(playlist) }
        }
    }

    var hasMore: Bool { hasMorePages }

    func loadIfNeeded() async {
        guard case .idle = state else { return }
        state = .loading
        userID = await service.currentUserID()
        guard userID != nil else {
            state = Task.isCancelled ? .idle : .failed(Self.unknownUserMessage)
            return
        }
        do {
            try await fill(upTo: Self.screenful)
            state = .loaded(())
        } catch {
            // Closed before the list came: that isn't a failure, and the next time starts over.
            state = error.isCancellation ? .idle : .failed(error.localizedDescription)
        }
    }

    /// Try Again: loads the list from the start.
    func reload() async {
        guard !state.isLoading else { return }
        playlists = []
        nextOffset = 0
        hasMorePages = true
        loadingMoreFailed = false
        state = .idle
        await loadIfNeeded()
    }

    func loadMore(after index: Int) async {
        guard index >= playlists.count - 5 else { return }
        await loadMore()
    }

    func loadMore() async {
        guard hasMorePages, !isLoadingMore, state.value != nil else { return }
        isLoadingMore = true
        loadingMoreFailed = false
        defer { isLoadingMore = false }
        do {
            try await fill(upTo: playlists.count + Self.screenful)
        } catch {
            loadingMoreFailed = !error.isCancellation
        }
    }

    /// Puts a playlist just created at the top.
    private func insert(_ playlist: SimplifiedPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        playlists.insert(playlist, at: 0)
    }

    private func fill(upTo count: Int) async throws {
        while playlists.count < count, hasMorePages {
            guard let page = try await service.playlists(offset: nextOffset) else {
                hasMorePages = false
                break
            }
            nextOffset += page.items.count
            hasMorePages = page.hasMore && !page.items.isEmpty
            let known = Set(playlists.map(\.id))
            playlists += page.items.filter { $0.isEditable(byUserID: userID) && !known.contains($0.id) }
        }
    }
}
