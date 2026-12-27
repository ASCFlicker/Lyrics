import SwiftUI

/// An artist page, opened through `AppRoute.artist`: the artist's picture and genres, Play,
/// Shuffle and Follow, a few songs, a "Latest release" card, and shelves of albums, singles and
/// EPs, compilations and the albums they appear on.
struct ArtistView: View {
    let id: String

    @StateObject private var model: ArtistPageModel
    @Environment(\.knownPages) private var known

    init(id: String) {
        self.id = id
        _model = StateObject(wrappedValue: ArtistPageModel(id: id))
    }

    var body: some View {
        Group {
            if let message = model.state.failureMessage {
                ErrorStateView(message: message) { Task { await model.load() } }
                    .browseSurface()
            } else if let artist = model.artist ?? known?.artist(id: id) {
                ArtistContent(model: model, artist: artist)
            } else {
                LoadingStateView()
                    .browseSurface()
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
    /// The model's, or until that has loaded, the one its row had.
    let artist: FullArtist

    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.browseInset) private var inset
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The songs and their hearts have loaded.
    @State private var hasSongs = false
    /// The header's, so the Latest Release card lines up with it.
    @State private var headerWidth: CGFloat?

    var body: some View {
        let isHorizontal = CollectionHeader.isHorizontal(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            width: headerWidth
        )
        // As large as the picture gets, along the top of the page.
        let artworkURL = artist.images.url(fitting: 440)
        let standIn = ArtworkCache.standIn(for: artist.images)
        CollectionPage(artworkURL: artworkURL, standIn: standIn, showsPicture: artworkURL != nil) {
            ArtistHeader(model: model, artist: artist, artworkURL: artworkURL, standIn: standIn)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { headerWidth = $0 }
        } content: { header in
            releases(under: header, inset: inset, isHorizontal: isHorizontal)
        }
    }

    private func releases(under header: (some View)?, inset: CGFloat, isHorizontal: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let header {
                    header.padding(.horizontal, inset)
                }

                if hasSongs {
                    ArtistSongs(model: model, artistName: artist.name)
                        .padding(.horizontal, inset)
                }

                if let latest = model.latestRelease {
                    LatestReleaseCard(album: latest, maxWidth: isHorizontal ? CollectionHeader.horizontalWidth : 560)
                        .padding(.horizontal, inset)
                }

                ForEach(model.visibleGroups, id: \.self) { group in
                    // The latest one has its card above.
                    let albums = model.albums(in: group).filter { group == .appearsOn || $0.id != model.latestRelease?.id }
                    if !albums.isEmpty {
                        AlbumShelf(model: model, group: group, albums: albums, inset: inset, isRightPage: header == nil)
                    }
                }

                if model.artist == nil || model.isLoadingShelves {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Loading releases")
                } else if model.visibleGroups.isEmpty, model.releasesFailed {
                    VStack(spacing: 8) {
                        Text("Couldn't load the releases")
                            .font(.subheadline)
                            .foregroundStyle(.paleInk)
                        Button("Try Again") { Task { await model.load() } }
                            .buttonStyle(.glass)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, inset)
                } else if model.visibleGroups.isEmpty {
                    Text("No releases to show.")
                        .font(.subheadline)
                        .foregroundStyle(.paleInk)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, inset)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, PlayerStyle.inset + miniPlayerHeight)
            .animation(.easeOut(duration: 0.25), value: model.visibleGroups)
            .animation(.easeOut(duration: 0.25), value: hasSongs)
        }
        .loadsLikes(
            of: model.songs.isEmpty ? nil : model.songs.filter(SongQuickActions.canLike).map(\.playURI),
            isReady: $hasSongs
        )
        .fadesAboveMiniPlayer()
        .refreshable { await model.load() }
    }
}

private struct ArtistSongs: View {
    @ObservedObject var model: ArtistPageModel
    let artistName: String

    @ObservedObject private var library = LibraryStore.shared
    @State private var showsAll = false

    /// How many there are before Show More.
    private static let count = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Songs")
                    .font(PlayerStyle.title)
                    .foregroundStyle(.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if model.songs.count > Self.count {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) { showsAll.toggle() }
                    } label: {
                        SeeAllLabel(isOpen: showsAll).contentShape(.rect)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel(showsAll ? "Show Fewer Songs" : "Show More Songs")
                }
            }
            VStack(spacing: 16) {
                let songs = showsAll ? model.songs : Array(model.songs.prefix(Self.count))
                ForEach(songs, id: \.playURI) { song in
                    TrackRow(
                        track: song, albumArtists: artistName,
                        onPlay: { Task { await model.play(song) } },
                        isLiked: library.savedState(for: song.playURI) == true
                    )
                    .ruled(song.playURI != songs.last?.playURI, gap: 16)
                }
            }
        }
    }
}

/// The artist's name over their picture, with Follow beside it; or under a round one where the page
/// has no picture of its own.
private struct ArtistHeader: View {
    let model: ArtistPageModel
    let artist: FullArtist
    let artworkURL: URL?
    let standIn: PlatformImage?

    @Environment(\.pictureRoom) private var pictureRoom
    @Environment(\.collectionHeaderRoom) private var room
    @ScaledMetric(relativeTo: .largeTitle) private var nameSize: CGFloat = 44

    var body: some View {
        if let pictureRoom {
            VStack(alignment: .leading, spacing: PlayerStyle.artworkGap) {
                VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                    Text(artist.name)
                        .font(.system(size: nameSize, weight: .bold))
                        .foregroundStyle(.ink)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)
                    if let genres = ArtistPageModel.genresText(of: artist), !genres.isEmpty {
                        Text(genres)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.ink)
                            .lineLimit(2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .shadow(color: .black.opacity(0.3), radius: 8)
                // Play is where every page has it.
                HStack(spacing: 12) {
                    FollowButton(model: model, artistName: artist.name, isLeading: true)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    CollectionActions(contextURI: artist.uri, onPlay: play, onShuffle: shuffle)
                }
            }
            // Play and Shuffle sit across the picture's lower edge, where it has faded.
            .frame(minHeight: isWholePage ? nil : pictureRoom + 12, alignment: .bottom)
        } else {
            CollectionHeader(
                artworkURL: artworkURL,
                standIn: standIn,
                title: artist.name,
                subtitle: ArtistPageModel.genresText(of: artist),
                placeholderSymbol: "music.microphone",
                artworkID: artist.id,
                isRound: true,
                contextURI: artist.uri,
                onPlay: play,
                onShuffle: shuffle,
                accessory: { AnyView(FollowButton(model: model, artistName: artist.name, isLeading: $0)
                    .frame(maxWidth: .infinity, alignment: $0 ? .leading : .center)) }
            )
        }
    }

    private var isWholePage: Bool {
        if case .wholePage = room { true } else { false }
    }

    private func play() { Task { await model.play() } }
    private func shuffle() { Task { await model.shuffle() } }
}

/// Follow / Following, hidden when Spotify won't say which it is. Keeps its place while asking.
private struct FollowButton: View {
    @ObservedObject var model: ArtistPageModel
    let artistName: String
    var isLeading = false

    private var isAsking: Bool {
        model.isFollowing == nil && (model.artist == nil || model.isLoadingShelves)
    }

    var body: some View {
        if model.isFollowing != nil || isAsking {
            let isFollowing = model.isFollowing ?? false
            VStack(alignment: isLeading ? .leading : .center, spacing: 6) {
                Button {
                    Task { await model.toggleFollow() }
                } label: {
                    Label(
                        isFollowing ? "Following" : "Follow",
                        systemImage: isFollowing ? "checkmark" : "plus"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.ink)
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
                        .foregroundStyle(.paleInk)
                }
            }
            .animation(.default, value: isFollowing)
            .opacity(isAsking ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: isAsking)
            .disabled(isAsking)
            .accessibilityHidden(isAsking)
            // Not for the answer coming in.
            .sensoryFeedback(.selection, trigger: model.isFollowing) { old, _ in old != nil }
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
                .foregroundStyle(.ink)
                .accessibilityAddTraits(.isHeader)
            PageLink(.album(id: album.id)) {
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
                            .foregroundStyle(.ink)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        // The date above has the year.
                        Text(ArtistAlbumTile.kind(of: album, showsYear: album.releaseDate == nil))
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
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: PlayerStyle.boxRadius + 4))
                .growsInto(.album(id: album.id), showing: .album(album), cornerRadius: PlayerStyle.boxRadius + 4)
            }
            .buttonStyle(.pressable)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// A horizontal row of one discography section, loading more as its end scrolls into view.
private struct AlbumShelf: View {
    @ObservedObject var model: ArtistPageModel
    let group: ArtistAlbumGroup
    let albums: [SimplifiedAlbum]
    let inset: CGFloat
    /// The artist is to its left, on an open iPhone Duo.
    let isRightPage: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(group.title)
                .font(PlayerStyle.title)
                .foregroundStyle(.ink)
                .padding(.horizontal, inset)
                .accessibilityAddTraits(.isHeader)
                // See `PageLink`.
                .zIndex(1)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: PlayerStyle.artworkGap) {
                    ForEach(albums) { album in
                        PageLink(.album(id: album.id)) {
                            ArtistAlbumTile(album: album, showsArtists: group == .appearsOn)
                        }
                        .buttonStyle(.pressable)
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
                                .foregroundStyle(.paleInk)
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
            .fadesOffStart(isRightPage, margin: inset)
            .scrollIndicators(.hidden)
        }
    }
}

/// Cover, name and year (or artists, for albums the artist only appears on).
struct ArtistAlbumTile: View {
    let album: SimplifiedAlbum
    var showsArtists = false

    /// Two and the gap between them are as wide as iPhone Duo's right page.
    static let side: CGFloat = 168

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var scaledSide: CGFloat = ArtistAlbumTile.side

    var body: some View {
        let width = dynamicTypeSize.isAccessibilitySize ? 104 : min(scaledSide, 200)
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(
                url: album.artworkURL(fitting: width),
                cornerRadius: PlayerStyle.coverRadius,
                hasShadow: true
            ) {
                LibraryArtwork(id: album.id, symbol: "square.stack")
            }
            .frame(width: width, height: width)
            .zoomsInto(.album(id: album.id), showing: .album(album))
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
                .foregroundStyle(.ink)
                .lineLimit(isLarge ? 2 : 1, reservesSpace: reservesSpace)
            Text(showsArtists ? album.artistNames : Self.kind(of: album))
                .font(.footnote)
                .foregroundStyle(.paleInk)
                // A year and type fit on one line; several artists may not.
                .lineLimit(isLarge ? 2 : 1, reservesSpace: reservesSpace && showsArtists)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "2024 · Single".
    static func kind(of album: SimplifiedAlbum, showsYear: Bool = true) -> String {
        let type = album.albumType.map(\.localizedCapitalized)
        return [showsYear ? album.releaseYear : nil, type].compactMap { $0 }.joined(separator: " · ")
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
