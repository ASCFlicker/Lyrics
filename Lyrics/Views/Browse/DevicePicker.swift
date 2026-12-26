import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The Spotify Connect device picker: the account's devices, with the active one marked.
/// Tapping one moves playback there. `ConnectDeviceResolver` also shows it, with `onChoose`
/// set, to ask where a play request should go when no device is active.
struct DevicePicker: View {
    @ObservedObject var store: DeviceStore
    /// Set when answering "where should this play?"; picking a device then hands it back
    /// rather than moving playback.
    var onChoose: ((ConnectDevice) -> Void)? = nil
    var onClose: () -> Void = {}

    @ObservedObject private var player = SpotifyPlayerService.shared
    @Environment(\.colorSchemeContrast) private var contrast

    private var isChoosing: Bool { onChoose != nil }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(isChoosing ? "Play On" : "Devices")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    if isChoosing {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", action: onClose)
                        }
                    } else {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: onClose)
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await store.refresh(force: true) }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                }
        }
        .task { await store.refresh(force: true) }
        .onChange(of: store.generation) { onClose() }
        #if os(macOS)
        .frame(minWidth: 360, idealWidth: 400, minHeight: 320, idealHeight: 420)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if store.devices.isEmpty {
            Group {
                if !store.hasLoaded, let error = store.errorMessage {
                    ErrorStateView(message: error) { Task { await store.refresh(force: true) } }
                } else if !store.hasLoaded {
                    LoadingStateView()
                } else {
                    NoDevicesView { await store.refresh(force: true) }
                }
            }
            .browseSurface()
        } else {
            List {
                // The notes are rows: a plain list pins section headers and footers over the
                // devices, with nothing behind them.
                Section {
                    if isChoosing {
                        Text("Nothing is playing on Spotify right now. Choose where to play.")
                            .font(PlayerStyle.subtitle)
                            .foregroundStyle(PlayerStyle.secondaryText(contrast))
                            .browseRow()
                    }
                    ForEach(store.devices) { device in
                        DeviceRow(device: device, isTransferring: store.isTransferring(to: device))
                            .rowTap { pick(device) }
                            .disabled(!device.canPlay || store.transferringTo != nil)
                            .browseRow()
                    }
                    Text("Don't see a device? Open Spotify on it and check it's signed in to the same account.")
                        .font(.footnote)
                        .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        .browseRow()
                }
                .listSectionSeparator(.hidden)

                if store.playableDevices.isEmpty {
                    Section {
                        OpenSpotifyButton()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .browseRow()
                    }
                    .listSectionSeparator(.hidden)
                }

                if let error = store.errorMessage {
                    Section {
                        Label {
                            Text(error)
                                .foregroundStyle(.white)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .glassEffect(.regular.tint(.red.opacity(0.25)), in: .rect(cornerRadius: PlayerStyle.coverRadius))
                        .browseRow()
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .contentMargins(.bottom, PlayerStyle.inset, for: .scrollContent)
            .browseList()
            .refreshable { await store.refresh(force: true) }
        }
    }

    private func pick(_ device: ConnectDevice) {
        guard device.canPlay, store.transferringTo == nil else { return }
        if let onChoose {
            onChoose(device)
            return
        }
        guard !device.isActive else {
            onClose()
            return
        }
        Task {
            // Playing stays playing and paused stays paused on the new device.
            if await store.transfer(to: device, play: player.isPlaying) {
                onClose()
            } else if let error = store.errorMessage {
                MessageTimer.speak(error)
            }
        }
    }
}

/// One device: type icon, name, what it can do, and a check on the active one.
struct DeviceRow: View {
    let device: ConnectDevice
    var isTransferring = false

    @ScaledMetric(relativeTo: .title2) private var badgeSize: CGFloat = 44
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // As in `TrackRow`.
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        layout {
            Image(systemName: device.kind.symbolName)
                .font(.title3.weight(.semibold))
                .foregroundStyle(device.isActive ? Color.green : .white.opacity(0.85))
                .frame(width: badgeSize, height: badgeSize)
                .background(
                    device.isActive ? Color.green.opacity(0.2) : Color.white.opacity(0.08),
                    in: .circle
                )
                .opacity(device.canPlay ? 1 : 0.5)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                Text(device.name)
                    .font(.body.weight(device.isActive ? .semibold : .regular))
                    .foregroundStyle(nameColor)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(PlayerStyle.secondaryText(contrast))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isTransferring {
                ProgressView()
                    .tint(.white)
            } else if device.isActive {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: PlayerStyle.coverRadius)
                .fill(device.isActive ? Color.green.opacity(0.14) : Color.white.opacity(device.canPlay ? 0.06 : 0.03))
        }
        .overlay {
            if device.isActive {
                RoundedRectangle(cornerRadius: PlayerStyle.coverRadius)
                    .stroke(.green.opacity(0.35), lineWidth: 1)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(device.name)
        .accessibilityValue([device.isActive ? "Active" : nil, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(device.isActive ? .isSelected : [])
    }

    /// A device that can't play is dimmed, but not so far that why it can't is hard to read.
    private var nameColor: Color {
        if device.isActive { return .green }
        return device.canPlay ? .white : PlayerStyle.secondaryText(contrast)
    }

    /// "Listening on", what can't be done, and the volume when Spotify can set it.
    var detail: String? {
        var parts: [String] = []
        if device.isRestricted || device.deviceID == nil {
            parts.append("Can't be controlled from this app")
        }
        if device.isPrivateSession {
            parts.append("Private session")
        }
        if device.supportsVolume, let volume = device.volumePercent {
            parts.append("Volume \(volume)%")
        } else if !device.supportsVolume, device.canPlay {
            parts.append("Fixed volume")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// No devices at all: Spotify isn't open anywhere on the account.
private struct NoDevicesView: View {
    let refresh: () async -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ContentUnavailableView {
            Label("No Devices", systemImage: "speaker.slash")
                .foregroundStyle(.white)
        } description: {
            Text("Open Spotify on this device or another one, then try again.")
                .foregroundStyle(PlayerStyle.secondaryText(contrast))
        } actions: {
            OpenSpotifyButton()
            Button("Try Again") { Task { await refresh() } }
                .buttonStyle(.glass)
        }
        .fillsPage()
    }
}

/// Opens the Spotify app, so it shows up as a device.
struct OpenSpotifyButton: View {
    var body: some View {
        Button {
            SpotifyApp.open()
        } label: {
            Label("Open Spotify", systemImage: "arrow.up.forward.app")
        }
        .buttonStyle(.greenProminent)
        .tint(.green)
    }
}

enum SpotifyApp {
    /// Spotify on the App Store, for when it isn't installed.
    static let appStoreURL = URL(string: "https://apps.apple.com/app/id324684580")!
    static let webPlayerURL = URL(string: "https://open.spotify.com")!

    /// Opens Spotify: the app if it's installed, otherwise the App Store (iOS) or the web
    /// player (Mac). Feature 7 adds waking it up and starting playback on iPhone.
    @MainActor
    static func open() {
        #if os(macOS)
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(webPlayerURL)
        }
        #else
        Task {
            if await !UIApplication.shared.open(URL(string: "spotify:")!) {
                await UIApplication.shared.open(appStoreURL)
            }
        }
        #endif
    }
}

/// The device button beside the song on Now Playing and in the mini player. It opens the
/// picker, and when another device is playing it turns green and, where there's room, names
/// it ("Living Room"). On iPhone it stays an icon, as a name would squeeze the song's title.
struct DeviceButton: View {
    enum Style {
        /// Bare icon, for the mini player.
        case plain
        /// A glass circle (a capsule with a device name), matching Now Playing's header buttons.
        case glass
        /// An item in a system toolbar: a symbol and a title, so the system can show it down
        /// the side of iPhone Duo's screen, across a bar, or in its overflow menu.
        case toolbar
    }

    var style: Style = .plain
    /// Whether the picker shows, when the view around the button presents it rather than the
    /// button. Now Playing does: its button moves between the header and the side toolbar as
    /// iPhone Duo turns, and a picker the button presented would close with the old button.
    var picker: Binding<Bool>? = nil
    /// Whether there's room for the device's name here, in a layout large enough to show it.
    var hasRoomForName = true

    @ObservedObject private var store = DeviceStore.shared
    @ObservedObject private var player = SpotifyPlayerService.shared
    @State private var isPickerShown = false
    @Environment(\.isLargeLayout) private var isLargeLayout

    /// How often the devices are listed again while the button is on screen. The store skips
    /// a refresh when another button just did one.
    private static let refreshInterval: Duration = .seconds(30)

    var body: some View {
        let remote = store.remoteActiveDevice
        let name = Self.shownName(of: remote, isLargeLayout: isLargeLayout && hasRoomForName)
        styled(button(remote: remote, name: name), hasName: name != nil)
            .accessibilityLabel("Devices")
            .accessibilityValue(remote.map { "Playing on \($0.name)" } ?? "")
            .accessibilityHint("Chooses where Spotify plays")
            .help(remote.map { "Playing on \($0.name)" } ?? "Devices")
            .animation(.easeInOut(duration: 0.2), value: remote?.id)
            .sheet(isPresented: picker == nil ? $isPickerShown : .constant(false)) {
                DevicePicker(store: store, onClose: { isPickerShown = false })
                    .presentationDetents([.medium, .large])
            }
            // A new song is a good moment to check, as playback may have moved with it, and so is
            // coming back on screen. A hidden window doesn't end this by itself.
            .task(id: RefreshKey(trackID: player.track?.id, isOutOfSight: player.isOutOfSight)) {
                while !Task.isCancelled, Self.refreshes(isSignedIn: Self.canAskSpotify, isOutOfSight: player.isOutOfSight) {
                    await store.refresh()
                    try? await Task.sleep(for: Self.refreshInterval)
                }
            }
    }

    private struct RefreshKey: Equatable {
        let trackID: String?
        let isOutOfSight: Bool
    }

    /// Whether to keep the list fresh: someone is signed in, and the button can be seen (the
    /// app may be running unseen for the floating lyrics or Up Next).
    nonisolated static func refreshes(isSignedIn: Bool, isOutOfSight: Bool) -> Bool {
        isSignedIn && !isOutOfSight
    }

    /// The playing device's name, on iPad and in Mac windows with room for it. iPhones, narrow
    /// iPad split views and small Mac windows get the green icon alone.
    static func shownName(of remote: ConnectDevice?, isLargeLayout: Bool) -> String? {
        isLargeLayout ? remote?.name : nil
    }

    @ViewBuilder
    private func button(remote: ConnectDevice?, name: String?) -> some View {
        if style == .toolbar {
            Button {
                showPicker()
            } label: {
                Label("Devices", systemImage: remote?.kind.symbolName ?? "hifispeaker.2")
            }
            .tint(Tint(style: style, remote: remote).color)
        } else {
            labelledButton(remote: remote, name: name)
        }
    }

    private func showPicker() {
        if let picker {
            picker.wrappedValue = true
        } else {
            isPickerShown = true
        }
    }

    private func labelledButton(remote: ConnectDevice?, name: String?) -> some View {
        Button {
            showPicker()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: remote?.kind.symbolName ?? "hifispeaker.2")
                    .font(.body.weight(.semibold))
                if let name {
                    Text(name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .atMost(width: 120)
                }
            }
            .foregroundStyle(Tint(style: style, remote: remote).shapeStyle)
            .frame(minWidth: style == .glass ? 24 : 44, minHeight: style == .glass ? 24 : 44)
            .contentShape(.rect)
        }
    }

    @ViewBuilder
    private func styled(_ button: some View, hasName: Bool) -> some View {
        switch style {
        case .plain:
            button.buttonStyle(.plain)
        case .glass:
            button
                .buttonStyle(.glass)
                .buttonBorderShape(hasName ? .capsule : .circle)
                .controlSize(.large)
        case .toolbar:
            button
        }
    }

    /// Green while another device plays; otherwise grey in the mini player and white on Now
    /// Playing's glass or toolbar, like the buttons beside it.
    enum Tint: Equatable {
        case green, white, secondary

        init(style: Style, remote: ConnectDevice?) {
            if remote != nil {
                self = .green
            } else {
                self = style == .plain ? .secondary : .white
            }
        }

        /// For a toolbar item, which takes a tint rather than a foreground style.
        var color: Color? {
            switch self {
            case .green: .green
            case .white, .secondary: nil
            }
        }

        var shapeStyle: AnyShapeStyle {
            switch self {
            case .green: AnyShapeStyle(.green)
            case .white: AnyShapeStyle(.white)
            case .secondary: AnyShapeStyle(.secondary)
            }
        }
    }

    private static var canAskSpotify: Bool {
        #if DEBUG
        if DemoSong.isActive { return true }
        #endif
        return SpotifyAuthService.shared.isAuthenticated
    }
}

/// Shows `DevicePicker` over whatever is on screen to ask where a play request should go.
/// It's presented from UIKit or AppKit, since no SwiftUI view is sure to be on screen when a
/// play request fails (the mini player and Now Playing's controls hide while nothing plays).
@MainActor
final class DevicePickerPresenter: DeviceChooser {
    func chooseDevice(from store: DeviceStore) async -> ConnectDevice? {
        await withCheckedContinuation { continuation in
            let session = ChoiceSession(continuation: continuation)
            let picker = DevicePicker(
                store: store,
                onChoose: { session.finish($0) },
                onClose: { session.finish(nil) }
            )
            // Swiping the sheet away, or anything else that closes it, counts as Cancel.
            .onDisappear { session.finish(nil) }
            .preferredColorScheme(.dark)

            #if os(macOS)
            let host = NSHostingController(rootView: picker)
            // Not over the floating lyrics, which are a panel.
            let windows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.windows.filter(\.isVisible)
            guard let window = windows.first(where: { !($0 is NSPanel) }),
                  let presenter = window.contentViewController
            else {
                session.finish(nil)
                return
            }
            session.dismiss = { [weak host, weak presenter] in
                if let host, let presenter { presenter.dismiss(host) }
            }
            presenter.presentAsSheet(host)
            #else
            let host = UIHostingController(rootView: picker)
            if let sheet = host.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            guard let presenter = Self.topViewController() else {
                session.finish(nil)
                return
            }
            session.dismiss = { [weak host] in host?.dismiss(animated: true) }
            presenter.present(host, animated: true)
            #endif
        }
    }

    #if os(iOS)
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
            + scenes.flatMap(\.windows)
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
    #endif

    /// Answers the continuation once, whichever way the picker closes, and closes it.
    private final class ChoiceSession {
        private var continuation: CheckedContinuation<ConnectDevice?, Never>?
        var dismiss: (() -> Void)?

        init(continuation: CheckedContinuation<ConnectDevice?, Never>) {
            self.continuation = continuation
        }

        @MainActor
        func finish(_ device: ConnectDevice?) {
            guard let continuation else { return }
            self.continuation = nil
            dismiss?()
            dismiss = nil
            continuation.resume(returning: device)
        }
    }
}

extension View {
    /// As wide as it needs to be, up to `width`. `frame(maxWidth:)` would take all of it, even for
    /// a short text.
    func atMost(width: CGFloat) -> some View {
        AtMostWidth(width: width) { self }
    }
}

private struct AtMostWidth: Layout {
    let width: CGFloat

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
