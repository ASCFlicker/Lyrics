import SwiftUI

/// A playlist page, opened through `AppRoute.playlist`. Placeholder until feature 4
/// (Playlists) replaces this file's contents.
struct PlaylistView: View {
    let id: String

    var body: some View {
        EmptyStateView(title: "Playlist", systemImage: "music.note.list", message: "Coming soon.")
    }
}

/// "Add to Playlist…" in `TrackRow`'s context menu. Feature 4 (Playlists) fills it in; until
/// then it adds nothing to the menu.
struct AddToPlaylistMenuItem: View {
    /// The track or episode to add.
    let uri: String

    var body: some View {
        EmptyView()
    }
}
