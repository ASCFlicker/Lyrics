import SwiftUI

/// An artist page, opened through `AppRoute.artist`. Placeholder until feature 3 (Album and
/// artist pages) replaces this file's contents.
struct ArtistView: View {
    let id: String

    var body: some View {
        EmptyStateView(title: "Artist", systemImage: "music.microphone", message: "Coming soon.")
    }
}
