import SwiftUI

/// An album page, opened through `AppRoute.album`. Placeholder until feature 3 (Album and
/// artist pages) replaces this file's contents.
struct AlbumView: View {
    let id: String

    var body: some View {
        EmptyStateView(title: "Album", systemImage: "square.stack", message: "Coming soon.")
    }
}
