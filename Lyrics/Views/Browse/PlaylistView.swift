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
    @Environment(\.scenePhase) private var scenePhase
    /// The app has been in the background since the page last looked for changes.
    @State private var wasInBackground = false
    #endif
    /// Asks which songs are in Liked Songs as their rows show, so Like says Like or Liked.
    @State private var likeChecks = LikeCheckBatcher()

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
        } else if model.playlist == nil {
            LoadingStateView()
        } else {
            list
        }
    }

    private var list: some View {
        List {
            if let playlist = model.playlist {
                Section {
                    header(playlist)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }

            switch model.state.value {
            case .hiddenBySpotify:
                if let playlist = model.playlist {
                    PlaylistSongsHiddenView(playlist: playlist)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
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
                .listRowSeparator(.hidden)
                .task { if !model.loadingMoreFailed { await model.loadMore() } }
            case .visible where model.entries.isEmpty:
                EmptyStateView(title: "No Songs Yet", systemImage: "music.note.list", message: "Add songs from any song's menu with Add to Playlist.")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            case .visible:
                Section {
                    ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                        row(entry)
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
            case nil:
                EmptyView()
            }
        }
        .listStyle(.plain)
        .refreshable { await model.reload() }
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
        let canPlay = model.state.value == .visible && !model.entries.isEmpty
        return VStack(spacing: 8) {
            CollectionHeader(
                artworkURL: playlist.images.url(fitting: CollectionHeader.artworkSide),
                title: playlist.name,
                subtitle: playlist.owner.map { "By \($0.displayName ?? $0.id)" },
                detail: detailLine(playlist),
                placeholderSymbol: "music.note.list",
                onPlay: canPlay ? { Task { await model.play() } } : nil,
                onShuffle: canPlay ? { Task { await model.shuffle() } } : nil
            )
            if let description = playlist.plainDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func detailLine(_ playlist: SimplifiedPlaylist) -> String {
        var parts: [String] = []
        if playlist.collaborative {
            parts.append("Collaborative")
        } else if let isPublic = playlist.isPublic {
            parts.append(isPublic ? "Public" : "Private")
        }
        let count = model.total ?? playlist.itemCount
        if let count {
            var songs = count == 1 ? "1 song" : "\(count) songs"
            if !model.hasMore, model.loadedDurationMs > 0 {
                songs += ", " + Self.formatTotal(ms: model.loadedDurationMs)
            }
            parts.append(songs)
        }
        return parts.joined(separator: " · ")
    }

    /// `48 min`, `1 hr` or `2 hr 10 min`, as on album pages.
    static func formatTotal(ms: Int) -> String {
        AlbumPageModel.formatTotal(ms: ms)
    }

    /// One entry, with its swipes. A row takes one set of actions per edge, so Remove goes in
    /// with Like rather than in a swipe of its own.
    @ViewBuilder
    private func row(_ entry: PlaylistEntry) -> some View {
        let swipes = RowSwipes.playlistEntry(entry.item, canEditSongs: model.canEditSongs)
        switch entry.item.item {
        case .track(let track):
            SwipeableTrackRow(track: track) {
                play(entry)
            } moreTrailing: {
                if swipes.trailing.contains(.remove) {
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(entry) }
                }
            }
        case .episode(let episode):
            PlaylistEpisodeRow(
                episode: episode,
                swipes: swipes,
                onPlay: { play(entry) },
                onRemove: { remove(entry) }
            )
        case nil:
            Label("Unavailable song", systemImage: "nosign")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .accessibilityLabel("Unavailable song")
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
        if let playlist = model.playlist {
            #if os(iOS)
            if model.canEditSongs, !model.entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
            #endif
            #if os(macOS)
            ToolbarItem(placement: .primaryAction) {
                RefreshButton { await model.reload() }
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    if model.canEditDetails {
                        Button("Edit Details…", systemImage: "pencil") { isEditingDetails = true }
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

/// Shown in place of the songs of a playlist the user neither owns nor collaborates on.
struct PlaylistSongsHiddenView: View {
    let playlist: SimplifiedPlaylist

    var body: some View {
        VStack(spacing: 12) {
            Text("Spotify only shares the songs of playlists you own or collaborate on. You can still play this one, or open it in Spotify to see what's in it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button {
                    Task { await PlayService.shared.play(contextURI: playlist.uri) }
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.glassProminent)
                OpenInSpotifyButton(playlist: playlist)
                    .buttonStyle(.glass)
            }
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

/// A podcast episode in a playlist. Swipe it from the left to add it to the queue, as songs
/// do, and from the right to remove it (`onRemove`, where `swipes` offers it: playlists that
/// can be edited).
struct PlaylistEpisodeRow: View {
    let episode: Episode
    var swipes = RowSwipes(leading: [.queue])
    let onPlay: () -> Void
    var onRemove: () -> Void = {}

    /// Bumped when queueing works or fails, for the haptic.
    @State private var successes = 0
    @State private var failures = 0

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: (episode.images.isEmpty ? episode.show?.images ?? [] : episode.images).url(fitting: 44), cornerRadius: 4, placeholderSymbol: "mic")
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(episode.name)
                    .lineLimit(1)
                Text(episode.show?.name ?? "Podcast episode")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(TrackRow.formatDuration(ms: episode.durationMs))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        // A tap rather than a Button, as in `TrackRow`: a Button also fires when a sideways
        // swipe lets go inside the row, so swiping to queue or remove would play it.
        .onTapGesture(perform: onPlay)
        .contextMenu {
            Button("Play", systemImage: "play.fill", action: onPlay)
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward", action: queue)
            AddToPlaylistMenuItem(uri: episode.uri)
        }
        .swipeActions(edge: .leading) {
            if swipes.leading.contains(.queue) {
                Button(action: queue) {
                    Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                .tint(.indigo)
            }
        }
        // A long swipe never removes (`RowSwipes.allowsFullTrailingSwipe`).
        .swipeActions(edge: .trailing, allowsFullSwipe: swipes.allowsFullTrailingSwipe) {
            if swipes.trailing.contains(.remove) {
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
            }
        }
        .sensoryFeedback(.success, trigger: successes)
        .sensoryFeedback(.error, trigger: failures)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([episode.name, episode.show?.name ?? "Podcast episode", TrackRow.spokenDuration(ms: episode.durationMs)].joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onPlay)
        .accessibilityAction(named: "Add to Queue", queue)
    }

    private func queue() {
        Task {
            let queued = await SongQuickActions().queue(uri: episode.uri)
            if queued { successes += 1 } else { failures += 1 }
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

fileprivate extension LoadState {
    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}
