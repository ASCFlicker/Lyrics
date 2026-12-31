import SwiftUI

// MARK: Add to Playlist

/// Asks the app shell to show the Add to Playlist sheet. A context menu can't hold a sheet
/// itself, so menus call `AddToPlaylistPresenter.shared.present(uris:)` and
/// `.addToPlaylistSheetHost()` near the root presents it.
@MainActor
@Observable
final class AddToPlaylistPresenter {
    static let shared = AddToPlaylistPresenter()

    struct Request: Identifiable {
        let id = UUID()
        let uris: [String]
    }

    var request: Request?

    func present(uris: [String]) {
        guard !uris.isEmpty else { return }
        request = Request(uris: uris)
    }
}

extension View {
    /// Presents the Add to Playlist sheet whenever `AddToPlaylistPresenter.shared` asks.
    func addToPlaylistSheetHost() -> some View {
        modifier(AddToPlaylistSheetHost())
    }
}

private struct AddToPlaylistSheetHost: ViewModifier {
    @State private var presenter = AddToPlaylistPresenter.shared

    func body(content: Content) -> some View {
        content.sheet(item: $presenter.request) { request in
            AddToPlaylistSheet(uris: request.uris)
        }
    }
}

/// Picks one of the user's own or collaborative playlists to add `uris` to, or creates a new
/// one with them.
struct AddToPlaylistSheet: View {
    let uris: [String]

    @StateObject private var model = PlaylistPickerModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isCreating = false
    /// Created in the New Playlist form; the songs are added once the form has closed.
    @State private var created: SimplifiedPlaylist?
    @State private var addingTo: String?
    @State private var added: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Add to Playlist")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let message = added ?? error {
                        Toast(text: message, isError: error != nil)
                            .padding(.bottom, 12)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: added ?? error)
        }
        .task { await model.loadIfNeeded() }
        .sheet(isPresented: $isCreating, onDismiss: addToCreated) {
            PlaylistDetailsForm(title: "New Playlist", confirmTitle: "Create") { name, description, isPublic in
                guard let playlist = await PlaylistDetailsForm.create(name: name, description: description, isPublic: isPublic) else { return false }
                created = playlist
                return true
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 460)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            LoadingStateView()
                .browseSurface()
        case .failed(let message):
            ErrorStateView(message: message) { Task { await model.reload() } }
                .browseSurface()
        case .loaded:
            List {
                Button {
                    created = nil
                    isCreating = true
                } label: {
                    newPlaylistRowLabel
                }
                .buttonStyle(.plain)
                .browseRow()

                ForEach(Array(model.playlists.enumerated()), id: \.element.id) { index, playlist in
                    PlaylistPickerRow(playlist: playlist, isAdding: addingTo == playlist.id)
                        .rowTap {
                            // A second tap, before the list is disabled.
                            guard addingTo == nil, added == nil else { return }
                            addingTo = playlist.id
                            Task { await add(to: playlist) }
                        }
                        .onAppear { Task { await model.loadMore(after: index) } }
                        .browseRow()
                }
                LibraryPagingRow(isLoading: model.isLoadingMore, hasFailed: model.loadingMoreFailed) {
                    Task { await model.loadMore() }
                }
                .browseRow()
            }
            .browseList()
            .disabled(addingTo != nil || added != nil)
        }
    }

    private var newPlaylistRowLabel: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        return layout {
            RoundedRectangle(cornerRadius: PlayerStyle.thumbnailRadius)
                .fill(.white.opacity(0.1))
                .overlay {
                    RoundedRectangle(cornerRadius: PlayerStyle.thumbnailRadius)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                }
                .overlay {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.ink)
                }
                .frame(width: LibraryItemRow.artworkSide, height: LibraryItemRow.artworkSide)
                .accessibilityHidden(true)

            Text("New Playlist…")
                .font(.headline)
                .foregroundStyle(.ink)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func add(to playlist: SimplifiedPlaylist) async {
        guard model.isCurrentSignIn else { return }
        addingTo = playlist.id
        error = nil
        defer { addingTo = nil }
        do {
            try await PlaylistService.shared.add(uris: uris, to: playlist.id)
            guard model.isCurrentSignIn else { return }
            await confirmAndDismiss("Added to \(playlist.name)")
        } catch {
            guard model.isCurrentSignIn else { return }
            self.error = error.localizedDescription
            MessageTimer.speak(error.localizedDescription)
        }
    }

    private func addToCreated() {
        guard let playlist = created else { return }
        created = nil
        Task { await add(to: playlist) }
    }

    private func confirmAndDismiss(_ message: String) async {
        added = message
        MessageTimer.speak(message)
        try? await Task.sleep(for: .milliseconds(900))
        dismiss()
    }
}

struct PlaylistPickerRow: View {
    let playlist: SimplifiedPlaylist
    var isAdding = false

    var body: some View {
        HStack(spacing: PlayerStyle.artworkGap) {
            LibraryItemRow(
                artworkURL: playlist.images.url(fitting: LibraryItemRow.artworkSide),
                title: playlist.name,
                subtitle: subtitle ?? "",
                id: playlist.id,
                symbol: "music.note.list"
            )
            if isAdding {
                ProgressView()
                    .tint(.white)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isAdding ? "Adding" : "")
    }

    private var subtitle: String? {
        var parts: [String] = []
        if playlist.collaborative { parts.append("Collaborative") }
        if let count = playlist.itemCount { parts.append(count == 1 ? "1 song" : "\(count) songs") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: New playlist

/// A "New Playlist" button for the Library's playlists list: asks for a name, creates the
/// playlist and opens it.
struct NewPlaylistButton: View {
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @State private var isCreating = false
    @State private var created: SimplifiedPlaylist?

    var body: some View {
        Button("New Playlist", systemImage: "plus") {
            created = nil
            isCreating = true
        }
        .sheet(isPresented: $isCreating, onDismiss: openCreated) {
            PlaylistDetailsForm(title: "New Playlist", confirmTitle: "Create") { name, description, isPublic in
                guard let playlist = await PlaylistDetailsForm.create(name: name, description: description, isPublic: isPublic) else { return false }
                created = playlist
                return true
            }
        }
    }

    private func openCreated() {
        guard let playlist = created else { return }
        created = nil
        navigation?.open(.playlist(id: playlist.id))
    }
}

// MARK: Details form

/// Name, description and public/private, for creating a playlist or editing one.
struct PlaylistDetailsForm: View {
    let title: String
    let confirmTitle: String
    @State var name = ""
    @State var description = ""
    @State var isPublic = false
    /// Collaborative playlists can't be public.
    var allowsPublic = true
    /// Returns whether it worked; the form closes when it did.
    let onSave: (_ name: String, _ description: String, _ isPublic: Bool) async -> Bool

    /// Set by a failing `onSave` that has nowhere else to show its error.
    @MainActor static var lastError: String?

    @Environment(\.dismiss) private var dismiss
    /// The save on its way. The form stays up until it's done or cancelled, so its result
    /// can't come after the form has closed.
    @State private var saving: Task<Void, Never>?
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    init(
        title: String,
        confirmTitle: String,
        name: String = "",
        description: String = "",
        isPublic: Bool = false,
        allowsPublic: Bool = true,
        onSave: @escaping (_ name: String, _ description: String, _ isPublic: Bool) async -> Bool
    ) {
        self.title = title
        self.confirmTitle = confirmTitle
        _name = State(initialValue: name)
        _description = State(initialValue: description)
        _isPublic = State(initialValue: isPublic)
        self.allowsPublic = allowsPublic
        self.onSave = onSave
    }

    private var isSaving: Bool { saving != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: prompt("My Playlist"))
                        .focused($nameFocused)
                        .submitLabel(.done)
                    TextField("Description", text: $description, prompt: prompt("Add an optional description"), axis: .vertical)
                        .lineLimit(2...5)
                }
                .modifier(FormGroupStyle())
                if allowsPublic {
                    Section {
                        Toggle("Public", isOn: $isPublic)
                    } footer: {
                        Text("Public playlists can appear on your Spotify profile.")
                            .foregroundStyle(.paleInk)
                    }
                    .modifier(FormGroupStyle())
                }
                if let error {
                    Section {
                        Label {
                            Text(error)
                                .foregroundStyle(.ink)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    }
                    .modifier(FormGroupStyle())
                }
            }
            .formStyle(.grouped)
            #if os(macOS)
            // Selected text would be on the page's white.
            .tint(nil as Color?)
            #endif
            .scrollContentBackground(.hidden)
            .browseSurface()
            // Only the fields, before the toolbar: Cancel has to work while a save hangs.
            .disabled(isSaving)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        saving?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(confirmTitle) { saving = Task { await save() } }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onAppear { nameFocused = name.isEmpty }
        }
        // Swiped away, it would leave the save going with nobody to act on what comes of it.
        .interactiveDismissDisabled(isSaving)
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 300)
        #endif
    }

    /// The system's placeholder gray is too faint over the backdrop.
    private func prompt(_ text: LocalizedStringKey) -> Text {
        Text(text).foregroundStyle(.paleInk)
    }

    /// Creates a playlist from what was typed, for whoever opened the form. `nil` when Spotify
    /// refused, which `lastError` then explains, or when the form was cancelled meanwhile, so
    /// that nothing is done with the playlist later. The request goes on then, as Spotify may
    /// have it already, and the Library shows the playlist if it's made.
    @MainActor
    static func create(name: String, description: String, isPublic: Bool, service: PlaylistService? = nil) async -> SimplifiedPlaylist? {
        let service = service ?? .shared
        let signIn = service.currentSignIn
        let request = Task {
            guard signIn == service.currentSignIn else { throw CancellationError() }
            return try await service.create(name: name, description: description, isPublic: isPublic)
        }
        do {
            let playlist = try await request.value
            return Task.isCancelled || signIn != service.currentSignIn ? nil : playlist
        } catch {
            if !error.isCancellation, !Task.isCancelled { lastError = error.localizedDescription }
            return nil
        }
    }

    private func save() async {
        error = nil
        Self.lastError = nil
        let saved = await onSave(name, description, isPublic)
        // Cancelled: the form is closing.
        guard !Task.isCancelled else { return }
        saving = nil
        if saved {
            dismiss()
        } else {
            let message = Self.lastError ?? "Couldn't save the playlist. Try again."
            error = message
            MessageTimer.speak(message)
        }
    }
}

/// Lets the backdrop show through a form's groups on iOS, whose own fill is an opaque gray.
/// Reduce Transparency keeps that fill. The Mac's groups are translucent already.
private struct FormGroupStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .listRowBackground(reduceTransparency ? nil : Color.white.opacity(0.1))
            .listRowSeparatorTint(.white.opacity(contrast == .increased ? 0.4 : 0.18))
        #else
        content
        #endif
    }
}
