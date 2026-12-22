import SwiftUI

/// Liked Songs: your saved songs, newest first, loaded a page at a time. Swipe a song from the
/// left to add it to the queue. Spotify won't play Liked Songs as a context for this app, so
/// Play, Shuffle and a tap on a song play a list of the loaded songs' URIs (see
/// `LibraryModel.playWindow`).
struct LibraryLikedSongsView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var pager: LibraryPager<SavedTrack>
    @ObservedObject private var store = LibraryStore.shared

    var body: some View {
        List {
            CollectionHeader(
                artworkURL: nil,
                title: "Liked Songs",
                subtitle: Self.subtitle(total: pager.total),
                placeholderSymbol: "heart.fill",
                onPlay: pager.items.isEmpty ? nil : { Task { await model.playLikedSongs() } },
                onShuffle: pager.items.isEmpty ? nil : { Task { await model.shuffleLikedSongs() } }
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            switch pager.state {
            case .idle, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
                    .listRowSeparator(.hidden)
                    .accessibilityLabel("Loading")
            case .failed(let message):
                ErrorStateView(message: message) {
                    Task { await pager.loadIfNeeded() }
                }
                .listRowSeparator(.hidden)
            case .loaded:
                if pager.items.isEmpty {
                    EmptyStateView(title: "No Liked Songs", systemImage: "heart", message: "Songs you like in Spotify show up here.")
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(Array(pager.items.enumerated()), id: \.offset) { index, saved in
                        // Swipe from the left to queue, as in Search and playlists. Every song
                        // here is liked already, so there's no Like from the right.
                        SwipeableTrackRow(track: saved.track, offersLike: false) {
                            Task { await model.playLikedSong(at: index) }
                        }
                        .onAppear {
                            Task { await pager.loadMore(after: index) }
                        }
                    }
                    LibraryPagingRow(isLoading: pager.isLoadingMore, hasFailed: pager.loadingMoreFailed) {
                        Task { await pager.loadMore() }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Liked Songs")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await pager.loadIfNeeded() }
        .refreshable { await model.refreshLikedSongs() }
        .toolbar {
            #if os(macOS)
            ToolbarItem { RefreshButton { await model.refreshLikedSongs() } }
            #endif
        }
        // The model has the change already (`LibraryModel.apply`); this asks for new songs.
        .onChange(of: store.revision) {
            Task { await pager.loadIfNeeded() }
        }
        .libraryMessage(model)
    }

    /// "1,234 songs", or a description until the count is known.
    static func subtitle(total: Int?) -> String {
        guard let total else { return "Songs you've liked" }
        return total == 1 ? "1 song" : "\(total.formatted()) songs"
    }
}
