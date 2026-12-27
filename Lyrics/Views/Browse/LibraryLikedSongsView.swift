import SwiftUI

/// Liked Songs: your saved songs, newest first, loaded a page at a time. Swipe a song from the
/// left to add it to the queue. Spotify won't play Liked Songs as a context for this app, so
/// Play, Shuffle and a tap on a song play a list of the loaded songs' URIs (see
/// `LibraryModel.playWindow`).
struct LibraryLikedSongsView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var pager: LibraryPager<SavedTrack>
    @ObservedObject private var store = LibraryStore.shared
    @State private var rows = LikedSongRows()
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight

    var body: some View {
        CollectionPage(artworkURL: OwnCover.likedSongs.url, standIn: OwnCover.likedSongs.image) {
            CollectionHeader(
                artworkURL: nil,
                title: "Liked Songs",
                subtitle: Self.subtitle(total: pager.total),
                ownCover: .likedSongs,
                onPlay: pager.items.isEmpty ? nil : { Task { await model.playLikedSongs() } },
                onShuffle: pager.items.isEmpty ? nil : { Task { await model.shuffleLikedSongs() } }
            )
        } content: { header in
            songs(under: header)
        }
        .navigationTitle("Liked Songs")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await pager.loadIfNeeded() }
        .toolbar {
            #if os(macOS)
            ToolbarItem { RefreshButton { await model.refreshLikedSongs() } }
            #endif
        }
        // The model has the change already (`LibraryModel.apply`); this asks for new songs.
        .onChange(of: store.revision) {
            Task { await pager.loadIfNeeded() }
        }
        .libraryMessage(model, miniPlayerHeight: miniPlayerHeight)
    }

    private func songs(under header: (some View)?) -> some View {
        List {
            if let header {
                header.browseRow()
            }

            switch pager.state {
            case .idle, .loading:
                RowPlaceholders(count: 8)
            case .failed(let message):
                ErrorStateView(message: message) {
                    Task { await pager.loadIfNeeded() }
                }
                .browseRow()
            case .loaded:
                if pager.items.isEmpty && !pager.hasMore {
                    EmptyStateView(title: "No Liked Songs", systemImage: "heart", message: "Songs you like in Spotify show up here.")
                        .browseRow()
                } else {
                    ForEach(rows.rows(of: pager.items)) { row in
                        // Swipe from the left to queue, as in Search and playlists. Every song
                        // here is liked already, so there's no Like from the right.
                        SwipeableTrackRow(track: row.track, offersLike: false) {
                            Task { await model.playLikedSong(at: row.index) }
                        }
                        .browseRow(isRuled: true)
                        .onAppear {
                            Task { await pager.loadMore(after: row.index) }
                        }
                    }
                    LibraryPagerFooter(pager: pager) {
                        Task { await pager.loadMore() }
                    }
                }
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .clearList()
        .refreshable { await model.refreshLikedSongs() }
    }

    /// "1,234 songs", or a description until the count is known.
    static func subtitle(total: Int?) -> String {
        guard let total else { return "Songs you've liked" }
        return total == 1 ? "1 song" : "\(total.formatted()) songs"
    }
}

/// A liked song and its place in the list. Rows go by the song rather than the place, so a
/// highlight or an open swipe stays with its song when others come and go above it.
struct LikedSongRow: Identifiable {
    struct ID: Hashable {
        let uri: String
        /// Tells a song listed twice apart, counted from the end as new songs go on top.
        let copy: Int
    }

    let id: ID
    let index: Int
    let track: Track

    static func rows(of songs: [SavedTrack]) -> [LikedSongRow] {
        var copies: [String: Int] = [:]
        let rows = songs.indices.reversed().map { index in
            let track = songs[index].track
            let copy = copies[track.playURI, default: 0]
            copies[track.playURI] = copy + 1
            return LikedSongRow(id: ID(uri: track.playURI, copy: copy), index: index, track: track)
        }
        return rows.reversed()
    }
}

/// Keeps the rows until the songs change. The list can hold thousands, and a like or a toast
/// updates it too. As in `LibraryOrder`, unchanged songs compare by shared storage first.
final class LikedSongRows {
    private var songs: [SavedTrack] = []
    private var rows: [LikedSongRow] = []

    func rows(of songs: [SavedTrack]) -> [LikedSongRow] {
        if songs != self.songs { rows = LikedSongRow.rows(of: songs) }
        self.songs = songs
        return rows
    }
}
