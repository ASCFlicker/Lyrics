import SwiftUI

/// A playlist page, opened through `AppRoute.playlist`: its header with Play and Shuffle, then
/// its songs a page at a time. The user's own and collaborative playlists can be edited (songs
/// removed and reordered; the owner can also rename it and change its description and
/// visibility). Other people's playlists show their details and an Open in Spotify button,
/// since Spotify doesn't share their songs with apps in Development Mode.
///
/// Songs swipe as in Search: from the left to add them to the queue, from the right to add
/// them to Liked Songs, with Remove beside Like (`RowSwipes.playlistEntry`).
struct PlaylistView: View {
    let id: String

    @StateObject private var model: PlaylistPageModel
    @ObservedObject private var service: PlaylistService
    @State private var isEditingDetails = false
    /// Tells this page from another one of the same playlist, which shares the model.
    @State private var viewID = UUID()
    @State private var isVisible = false
    @State private var hasOpened = false
    #if os(iOS)
    @State private var editMode = EditMode.inactive
    @Environment(\.scenePhase) private var scenePhase
    /// The app has been in the background since the page last looked for changes.
    @State private var wasInBackground = false
    #endif
    /// Asks which songs are in Liked Songs as their rows show, so Like says Like or Liked.
    @State private var likeChecks = LikeCheckBatcher()
    /// The first songs and their hearts have loaded.
    @State private var isReady = false
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.knownPages) private var known

    init(id: String, service: PlaylistService? = nil) {
        let service = service ?? .shared
        self.id = id
        self.service = service
        _model = StateObject(wrappedValue: service.page(for: id))
    }

    var body: some View {
        content
            .navigationTitle(model.playlist?.name ?? "Playlist")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbar }
            #if os(iOS)
            .environment(\.editMode, $editMode)
            #endif
            .task {
                let isOpening = !hasOpened
                hasOpened = true
                await model.loadIfNeeded(isOpening: isOpening)
            }
            .onAppear {
                isVisible = true
                model.appeared(viewID)
            }
            .onDisappear {
                isVisible = false
                model.disappeared(viewID)
            }
            .onChange(of: service.changes[id, default: 0]) { _, count in
                Task { await model.reload(forChange: count) }
            }
            // The playlist may have been changed in the Spotify app meanwhile.
            #if os(macOS)
            // The scene stays active here while another app is in front.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await model.cameBack(isVisible: isVisible) }
            }
            #else
            .onChange(of: scenePhase) {
                if scenePhase == .background {
                    wasInBackground = true
                } else if scenePhase == .active, wasInBackground {
                    wasInBackground = false
                    Task { await model.cameBack(isVisible: isVisible) }
                }
            }
            #endif
            .sheet(isPresented: $isEditingDetails) {
                if let playlist = model.playlist {
                    PlaylistDetailsForm(
                        title: "Edit Details",
                        confirmTitle: "Save",
                        name: playlist.name,
                        description: playlist.plainDescription ?? "",
                        isPublic: playlist.isPublic ?? false,
                        allowsPublic: !playlist.collaborative
                    ) { name, description, isPublic in
                        let saved = await model.updateDetails(name: name, description: description, isPublic: isPublic)
                        if !saved {
                            // Shown in the form rather than in an alert behind it.
                            PlaylistDetailsForm.lastError = model.editError
                            model.editError = nil
                        }
                        return saved
                    }
                }
            }
            .alert("Couldn't Change the Playlist", isPresented: Binding(
                // The other page of this playlist would show it too.
                get: { isVisible && model.editError != nil },
                set: { if !$0 { model.editError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.editError ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        if let message = model.state.failureMessage, model.playlist == nil {
            ErrorStateView(message: message) { Task { await model.reload() } }
                .browseSurface()
        } else if let playlist = model.playlist ?? known?.playlist(id: id) {
            CollectionPage(
                artworkURL: playlist.images.url(fitting: CollectionHeader.artworkSide),
                standIn: ArtworkCache.standIn(for: playlist.images)
            ) {
                header(playlist)
            } content: { header in
                list(under: header)
            }
        } else {
            LoadingStateView()
                .browseSurface()
        }
    }

    private func list(under header: (some View)?) -> some View {
        List {
            if let header {
                Section {
                    header.browseRow()
                }
                .listSectionSeparator(.hidden)
            }

            switch model.state.value {
            case .hiddenBySpotify:
                if let playlist = model.playlist {
                    PlaylistSongsHiddenView(playlist: playlist)
                        .browseRow()
                }
            case .visible where model.entries.isEmpty && model.hasMore:
                // Removing the last visible song leaves no row to ask for the next page.
                // Keep the task on a stable List row. Switching the button to a spinner
                // would otherwise cancel its own request, then immediately start another.
                VStack {
                    LibraryPagingRow(isLoading: model.isLoadingMore, hasFailed: model.loadingMoreFailed, hasPaused: true) {
                        Task { await model.loadMore() }
                    }
                }
                .frame(maxWidth: .infinity)
                .browseRow()
                .task { if !model.loadingMoreFailed { await model.loadMore() } }
            case .visible where model.entries.isEmpty:
                EmptyStateView(title: "No Songs Yet", systemImage: "music.note.list", message: "Add songs from any song's menu with Add to Playlist.")
                    .browseRow()
            case .visible where isReady:
                Section {
                    ForEach(LibraryRows(items: model.entries, id: \.id)) { rowEntry in
                        let entry = rowEntry.item
                        let index = rowEntry.index
                        row(entry)
                            .browseRow(isRuled: true)
                            .onAppear {
                                Task { await model.loadMore(after: index) }
                                if let track = entry.item.track {
                                    likeChecks.rowAppeared(track, nearby: songs(around: index))
                                }
                            }
                            .moveDisabled(!model.canEditSongs)
                            .deleteDisabled(!model.canEditSongs || entry.item.removableURI == nil)
                    }
                    .onDelete(perform: deleteAction)
                    .onMove(perform: moveAction)

                    LibraryPagingRow(isLoading: model.isLoadingMore, hasFailed: model.loadingMoreFailed) {
                        Task { await model.loadMore() }
                    }
                }
                .listSectionSeparator(.hidden)
            case .visible, nil:
                if model.playlist == nil || !model.entries.isEmpty {
                    RowPlaceholders(count: min(known?.playlist(id: id)?.itemCount ?? 8, 8))
                }
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .clearList()
        .refreshable { await model.reload() }
        // Only the first ones; the others ask as they show.
        .loadsLikes(
            of: model.state.value == nil
                ? nil : model.entries.prefix(20).compactMap(\.item.track).filter(SongQuickActions.canLike).map(\.playURI),
            isReady: $isReady
        )
    }

    private var deleteAction: ((IndexSet) -> Void)? {
        guard model.canEditSongs else { return nil }
        let displayed = model.entries
        return { offsets in
            let ids = Set(offsets.compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil })
            model.remove(at: IndexSet(model.entries.indices.filter { ids.contains(model.entries[$0].id) }))
        }
    }

    private var moveAction: ((IndexSet, Int) -> Void)? {
        guard model.canEditSongs else { return nil }
        let displayed = model.entries
        return { model.move(from: $0, to: $1, in: displayed) }
    }

    private func header(_ playlist: SimplifiedPlaylist) -> some View {
        let canPlay = (model.total ?? playlist.itemCount) != 0
        return CollectionHeader(
            artworkURL: playlist.images.url(fitting: CollectionHeader.artworkSide),
            standIn: ArtworkCache.standIn(for: playlist.images),
            title: playlist.name,
            subtitle: byline(playlist),
            notes: [(model.total ?? playlist.itemCount).map(Self.countText)].compactMap(\.self),
            length: !model.hasMore && model.loadedDurationMs > 0 ? AlbumPageModel.formatTotal(ms: model.loadedDurationMs) : nil,
            description: playlist.plainDescription,
            placeholderSymbol: "music.note.list",
            artworkID: playlist.id,
            contextURI: playlist.uri,
            onPlay: canPlay ? { Task { await model.play() } } : nil,
            onShuffle: canPlay ? { Task { await model.shuffle() } } : nil
        )
    }

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 song" : "\(count.formatted()) songs"
    }

    /// Whose it is, and who can see it.
    private func byline(_ playlist: SimplifiedPlaylist) -> String {
        let sharing = playlist.collaborative ? "Collaborative" : playlist.isPublic.map { $0 ? "Public" : "Private" }
        return [playlist.owner.map { $0.displayName ?? $0.id }, sharing].compactMap(\.self).joined(separator: " · ")
    }

    /// One entry, with its swipes. A row takes one set of actions per edge, so Remove goes in
    /// with Like rather than in a swipe of its own.
    @ViewBuilder
    private func row(_ entry: PlaylistEntry) -> some View {
        let swipes = RowSwipes.playlistEntry(entry.item, canEditSongs: model.canEditSongs)
        switch entry.item.item {
        case .track(let track):
            SwipeableTrackRow(track: track, showsLiked: true) {
                play(entry)
            } moreTrailing: {
                if swipes.trailing.contains(.remove) {
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(entry) }
                        // Not the page's white.
                        .tint(.red)
                }
            }
        case .episode(let episode):
            EpisodeRow(
                episode: episode,
                swipes: swipes,
                onPlay: { play(entry) },
                onRemove: { remove(entry) }
            )
        case nil:
            PlaylistUnavailableRow()
        }
    }

    /// The loaded songs near `index` that its like check can take along.
    private func songs(around index: Int) -> [Track] {
        let entries = model.entries
        return LikeCheckBatcher.songs(around: index, count: entries.count) { entries[$0].item.track }
    }

    /// A swipe or a tap can outlive the position the row had when it appeared.
    private func play(_ entry: PlaylistEntry) {
        Task {
            guard let index = model.entries.firstIndex(where: { $0.id == entry.id }) else { return }
            await model.play(at: index)
        }
    }

    private func remove(_ entry: PlaylistEntry) {
        guard let index = model.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        model.remove(at: [index])
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let playlist = model.playlist ?? known?.playlist(id: id) {
            #if os(iOS)
            if editMode == .active {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { withAnimation { editMode = .inactive } }
                }
            }
            #endif
            #if os(macOS)
            ToolbarItem(placement: .primaryAction) {
                RefreshButton { await model.reload() }
            }
            #endif
            #if os(iOS)
            if editMode != .active, model.offersEditing(of: playlist) {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit Songs", systemImage: "pencil") { withAnimation { editMode = .active } }
                }
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    if model.canEditDetails {
                        Button("Edit Details…", systemImage: "text.cursor") { isEditingDetails = true }
                    }
                    OpenInSpotifyButton(playlist: playlist)
                    if let url = playlist.webURL {
                        ShareLink(item: url)
                    }
                }
            }
        }
    }
}

/// A song Spotify no longer has, laid out like the songs around it.
private struct PlaylistUnavailableRow: View {
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // As in `TrackRow`.
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        layout {
            ArtworkPlaceholder(symbol: "nosign")
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: PlayerStyle.thumbnailRadius))
                // The symbol stays inside its tile.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            Text("Unavailable song")
                .font(.headline)
                .foregroundStyle(.paleInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Unavailable song")
    }
}

/// Shown in place of the songs of a playlist the user neither owns nor collaborates on.
struct PlaylistSongsHiddenView: View {
    let playlist: SimplifiedPlaylist

    var body: some View {
        VStack(spacing: 12) {
            Text("Spotify only shares the songs of playlists you own or collaborate on. You can still play this one here, or open it in Spotify to see what's in it.")
                .font(.subheadline)
                .foregroundStyle(.paleInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            OpenInSpotifyButton(playlist: playlist)
                .buttonStyle(.glass)
                .font(.body.weight(.semibold))
                .controlSize(.large)
        }
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Opens the playlist in the Spotify app, or on the web when the app isn't there.
struct OpenInSpotifyButton: View {
    let playlist: SimplifiedPlaylist

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open in Spotify", systemImage: "arrow.up.forward.app") {
            guard let app = playlist.spotifyAppURL else {
                playlist.webURL.map { openURL($0) }
                return
            }
            openURL(app) { accepted in
                if !accepted, let web = playlist.webURL {
                    openURL(web)
                }
            }
        }
    }
}

/// "Add to Playlist…" in `TrackRow`'s context menu: opens the Add to Playlist sheet, which
/// `.addToPlaylistSheetHost()` on the app shell presents.
struct AddToPlaylistMenuItem: View {
    /// The track or episode to add.
    let uri: String

    var body: some View {
        // Local files can't be added through the Web API.
        if !uri.hasPrefix("spotify:local:") {
            Button("Add to Playlist…", systemImage: "text.badge.plus") {
                AddToPlaylistPresenter.shared.present(uris: [uri])
            }
        }
    }
}
