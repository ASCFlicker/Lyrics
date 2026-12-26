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
                    .browseSurface()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await model.load() } }
                    .browseSurface()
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

    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The header's, so Follow and the Latest Release card line up with it.
    @State private var headerWidth: CGFloat?

    var body: some View {
        let inset = PlayerStyle.browseInset
        let isHorizontal = CollectionHeader.isHorizontal(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            width: headerWidth
        )
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                CollectionHeader(
                    artworkURL: artist.images.url(fitting: CollectionHeader.artworkSide),
                    title: artist.name,
                    subtitle: model.genresText,
                    placeholderSymbol: "music.microphone",
                    artworkID: artist.id,
                    isRound: true,
                    onPlay: { Task { await model.play() } },
                    onShuffle: { Task { await model.shuffle() } },
                    accessory: AnyView(FollowButton(model: model, artistName: artist.name, isLeading: isHorizontal))
                )
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { headerWidth = $0 }
                .padding(.horizontal, inset)

                if let latest = model.latestRelease {
                    LatestReleaseCard(album: latest, maxWidth: isHorizontal ? CollectionHeader.horizontalWidth : 560)
                        .padding(.horizontal, inset)
                }

                ForEach(model.visibleGroups, id: \.self) { group in
                    AlbumShelf(model: model, group: group, inset: inset)
                }

                if model.isLoadingShelves {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Loading releases")
                } else if model.visibleGroups.isEmpty, model.releasesFailed {
                    VStack(spacing: 8) {
                        Text("Couldn't load the releases")
                            .font(.subheadline)
                            .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        Button("Try Again") { Task { await model.load() } }
                            .buttonStyle(.glass)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, inset)
                } else if model.visibleGroups.isEmpty {
                    Text("No releases to show.")
                        .font(.subheadline)
                        .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, inset)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, PlayerStyle.inset + miniPlayerHeight)
        }
        .fadesAboveMiniPlayer()
        .browseSurface()
        .refreshable { await model.load() }
    }
}

/// Follow / Following, hidden while Spotify won't say which it is.
private struct FollowButton: View {
    @ObservedObject var model: ArtistPageModel
    let artistName: String
    var isLeading = false

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let isFollowing = model.isFollowing {
            VStack(alignment: isLeading ? .leading : .center, spacing: 6) {
                Button {
                    Task { await model.toggleFollow() }
                } label: {
                    Label(
                        isFollowing ? "Following" : "Follow",
                        systemImage: isFollowing ? "checkmark" : "plus"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glass)
                .disabled(model.isUpdatingFollow)
                .accessibilityLabel(isFollowing ? "Following \(artistName)" : "Follow \(artistName)")
                .accessibilityHint(isFollowing ? "Unfollows the artist" : "")

                if let error = model.followError {
                    Text(error)
                        .onAppear { MessageTimer.speak(error) }
                        .font(.footnote)
                        .foregroundStyle(PlayerStyle.secondaryText(contrast))
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: isLeading ? .leading : .center)
            .animation(.default, value: isFollowing)
        }
    }
}

/// The newest album or single, in a wide card.
private struct LatestReleaseCard: View {
    let album: SimplifiedAlbum
    let maxWidth: CGFloat

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let secondary = PlayerStyle.secondaryText(contrast)
        // As in `TrackRow`.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        VStack(alignment: .leading, spacing: 12) {
            Text("Latest Release")
                .font(PlayerStyle.title)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            NavigationLink(value: AppRoute.album(id: album.id)) {
                layout {
                    ArtworkView(
                        url: album.artworkURL(fitting: 88),
                        cornerRadius: PlayerStyle.thumbnailRadius,
                        hasShadow: true
                    ) {
                        LibraryArtwork(id: album.id, symbol: "square.stack")
                    }
                    .frame(width: 88, height: 88)
                    VStack(alignment: .leading, spacing: 3) {
                        if let date = album.releaseDate {
                            Text(AlbumReleaseDate.text(date, precision: album.releaseDatePrecision))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(secondary)
                        }
                        Text(album.name)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(ArtistAlbumTile.kind(of: album))
                            .font(PlayerStyle.subtitle)
                            .foregroundStyle(secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(secondary)
                    }
                }
                .padding(12)
                .contentShape(.rect)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: PlayerStyle.largeCoverRadius))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// A horizontal row of one discography section, loading more as its end scrolls into view.
private struct AlbumShelf: View {
    @ObservedObject var model: ArtistPageModel
    let group: ArtistAlbumGroup
    let inset: CGFloat

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let albums = model.albums(in: group)
        VStack(alignment: .leading, spacing: 12) {
            Text(group.title)
                .font(PlayerStyle.title)
                .foregroundStyle(.white)
                .padding(.horizontal, inset)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: PlayerStyle.artworkGap) {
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
                            .tint(.white)
                            .frame(width: ArtistAlbumTile.side, height: ArtistAlbumTile.side)
                    } else if model.shelves[group]?.loadingMoreFailed == true {
                        VStack(spacing: 8) {
                            Text("Couldn't load everything")
                                .font(.caption)
                                .foregroundStyle(PlayerStyle.secondaryText(contrast))
                                .multilineTextAlignment(.center)
                            Button("Try Again") { Task { await model.loadMore(group) } }
                                .buttonStyle(.glass)
                        }
                        .frame(minWidth: ArtistAlbumTile.side, minHeight: ArtistAlbumTile.side)
                    }
                }
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
    }
}

/// Cover, name and year (or artists, for albums the artist only appears on).
struct ArtistAlbumTile: View {
    let album: SimplifiedAlbum
    var showsArtists = false

    static let side: CGFloat = 150

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .subheadline) private var scaledSide: CGFloat = ArtistAlbumTile.side

    var body: some View {
        let width = dynamicTypeSize.isAccessibilitySize ? 104 : min(scaledSide, 180)
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(
                url: album.artworkURL(fitting: width),
                cornerRadius: PlayerStyle.coverRadius,
                hasShadow: true
            ) {
                LibraryArtwork(id: album.id, symbol: "square.stack")
            }
            .frame(width: width, height: width)
            ZStack(alignment: .topLeading) {
                // Titles wrap at these sizes. The shelf takes its height from the tiles loaded
                // first, so a longer title further along would run into the heading below.
                if dynamicTypeSize.isAccessibilitySize {
                    metadata(reservesSpace: true)
                        .hidden()
                }
                metadata(reservesSpace: false)
            }
        }
        // Large text gets more room than the cover, as on the Library's Recently Played cards.
        .containerRelativeFrame(.horizontal, alignment: .leading) { available, _ in
            dynamicTypeSize.isAccessibilitySize ? min(available, 400) : width
        }
        .accessibilityElement(children: .combine)
    }

    private func metadata(reservesSpace: Bool) -> some View {
        let isLarge = dynamicTypeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
            Text(album.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(isLarge ? 2 : 1, reservesSpace: reservesSpace)
            Text(showsArtists ? album.artistNames : Self.kind(of: album))
                .font(.footnote)
                .foregroundStyle(PlayerStyle.secondaryText(contrast))
                // A year and type fit on one line; several artists may not.
                .lineLimit(isLarge ? 2 : 1, reservesSpace: reservesSpace && showsArtists)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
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
