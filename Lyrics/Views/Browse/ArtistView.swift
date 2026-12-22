import SwiftUI

/// An artist page, opened through `AppRoute.artist`: the artist's picture and genres, Play,
/// Shuffle and Follow, a "Latest release" card, and shelves of albums, singles and EPs,
/// compilations and the albums they appear on. Spotify gives apps in Development Mode no
/// top-tracks list, so there's no "Popular" section.
struct ArtistView: View {
    let id: String

    @StateObject private var model: ArtistPageModel

    init(id: String) {
        self.id = id
        _model = StateObject(wrappedValue: ArtistPageModel(id: id))
    }

    var body: some View {
        Group {
            switch model.state {
            case .idle, .loading:
                LoadingStateView()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await model.load() } }
            case .loaded:
                if let artist = model.artist {
                    ArtistContent(model: model, artist: artist)
                }
            }
        }
        .navigationTitle(model.artist?.name ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.loadIfNeeded() }
    }
}

private struct ArtistContent: View {
    @ObservedObject var model: ArtistPageModel
    let artist: FullArtist

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(spacing: 4) {
                    CollectionHeader(
                        artworkURL: artist.images.url(fitting: CollectionHeader.artworkSide),
                        title: artist.name,
                        subtitle: model.genresText,
                        placeholderSymbol: "music.microphone",
                        isRound: true,
                        onPlay: { Task { await model.play() } },
                        onShuffle: { Task { await model.shuffle() } }
                    )
                    FollowButton(model: model, artistName: artist.name)
                }

                if let latest = model.latestRelease {
                    LatestReleaseCard(album: latest)
                        .padding(.horizontal)
                }

                ForEach(model.visibleGroups, id: \.self) { group in
                    AlbumShelf(model: model, group: group)
                }

                if model.isLoadingShelves {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Loading releases")
                } else if model.visibleGroups.isEmpty, model.releasesFailed {
                    VStack(spacing: 8) {
                        Text("Couldn't load the releases")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Try Again") { Task { await model.load() } }
                            .buttonStyle(.glass)
                    }
                    .frame(maxWidth: .infinity)
                } else if model.visibleGroups.isEmpty {
                    Text("No releases to show.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable { await model.load() }
    }
}

/// Follow / Following, hidden while Spotify won't say which it is.
private struct FollowButton: View {
    @ObservedObject var model: ArtistPageModel
    let artistName: String

    var body: some View {
        if let isFollowing = model.isFollowing {
            VStack(spacing: 6) {
                Button {
                    Task { await model.toggleFollow() }
                } label: {
                    Label(
                        isFollowing ? "Following" : "Follow",
                        systemImage: isFollowing ? "checkmark" : "plus"
                    )
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glass)
                .disabled(model.isUpdatingFollow)
                .accessibilityLabel(isFollowing ? "Following \(artistName)" : "Follow \(artistName)")
                .accessibilityHint(isFollowing ? "Double-tap to unfollow." : "")

                if let error = model.followError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(.default, value: isFollowing)
        }
    }
}

/// The newest album or single, in a wide card.
private struct LatestReleaseCard: View {
    let album: SimplifiedAlbum

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Latest Release")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            NavigationLink(value: AppRoute.album(id: album.id)) {
                HStack(spacing: 14) {
                    ArtworkView(url: album.artworkURL(fitting: 88), cornerRadius: 8)
                        .frame(width: 88, height: 88)
                    VStack(alignment: .leading, spacing: 3) {
                        if let date = album.releaseDate {
                            Text(AlbumReleaseDate.text(date, precision: album.releaseDatePrecision))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(album.name)
                            .font(.headline)
                            .lineLimit(2)
                        Text(ArtistAlbumTile.kind(of: album))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .contentShape(.rect)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
    }
}

/// A horizontal row of one discography section, loading more as its end scrolls into view.
private struct AlbumShelf: View {
    @ObservedObject var model: ArtistPageModel
    let group: ArtistAlbumGroup

    var body: some View {
        let albums = model.albums(in: group)
        VStack(alignment: .leading, spacing: 10) {
            Text(group.title)
                .font(.title3.bold())
                .padding(.horizontal)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink(value: AppRoute.album(id: album.id)) {
                            ArtistAlbumTile(album: album, showsArtists: group == .appearsOn)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if album.id == albums.last?.id {
                                Task { await model.loadMore(group) }
                            }
                        }
                    }
                    if model.shelves[group]?.isLoadingMore == true {
                        ProgressView()
                            .frame(width: ArtistAlbumTile.side, height: ArtistAlbumTile.side)
                    } else if model.shelves[group]?.loadingMoreFailed == true {
                        VStack(spacing: 8) {
                            Text("Couldn't load everything")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Try Again") { Task { await model.loadMore(group) } }
                                .buttonStyle(.glass)
                        }
                        .frame(minWidth: ArtistAlbumTile.side, minHeight: ArtistAlbumTile.side)
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// Cover, name and year (or artists, for albums the artist only appears on).
struct ArtistAlbumTile: View {
    let album: SimplifiedAlbum
    var showsArtists = false

    static let side: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ArtworkView(url: album.artworkURL(fitting: Self.side), cornerRadius: 8)
                .frame(width: Self.side, height: Self.side)
            Text(album.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text(showsArtists ? album.artistNames : Self.kind(of: album))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: Self.side, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "2024 · Single".
    static func kind(of album: SimplifiedAlbum) -> String {
        let type = album.albumType.map(\.localizedCapitalized)
        return [album.releaseYear, type].compactMap { $0 }.joined(separator: " · ")
    }
}

enum AlbumReleaseDate {
    /// "May 17, 2024", "May 2024" or "2024", as precise as Spotify says.
    static func text(_ date: String, precision: String?) -> String {
        let iso = Date.ISO8601FormatStyle(timeZone: .gmt)
        switch precision {
        case "day":
            if let parsed = try? Date(date, strategy: iso.year().month().day()) {
                return parsed.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
            }
        case "month":
            if let parsed = try? Date(date + "-01", strategy: iso.year().month().day()) {
                return parsed.formatted(Date.FormatStyle(timeZone: .gmt).year().month(.wide))
            }
        default:
            break
        }
        return String(date.prefix(4))
    }
}
