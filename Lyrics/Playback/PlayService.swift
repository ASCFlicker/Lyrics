import Foundation
import OSLog

/// Called when Spotify says there's no active device to play on. Feature 6 (Devices) provides
/// one that lists the devices, transfers playback or asks which to use; feature 7 wakes
/// Spotify on the iPhone. The default does nothing, so the call fails with "Open Spotify on a
/// device first".
@MainActor
protocol ActiveDeviceResolver: AnyObject {
    /// A device ID to retry the request on once, or `nil` to give up.
    func resolveNoActiveDevice() async -> String?
}

/// Gives up straight away.
@MainActor
final class NoActiveDeviceResolver: ActiveDeviceResolver {
    func resolveNoActiveDevice() async -> String? { nil }
}

/// The one place that starts playback from a browse screen: "play this album", "play these
/// songs from the third", "add to queue", "shuffle". It retries once through the
/// `ActiveDeviceResolver` when no device is active, and asks Now Playing to catch up right
/// after, rather than at its next poll.
@MainActor
final class PlayService: ObservableObject {
    /// Asks Spotify Connect for a device when none is active.
    static let shared = {
        let service = PlayService(deviceResolver: ConnectDeviceResolver.shared, upNext: .shared)
        service.onPlaybackStarting = { SpotifyPlayerService.shared.willStartPlayback() }
        return service
    }()

    /// The last failure, for a short message on screen; cleared after a few seconds.
    @Published private(set) var errorMessage: String?
    /// A short confirmation, such as "Added to queue"; cleared after a few seconds.
    @Published private(set) var confirmation: String?

    /// Finds a device when none is active.
    var deviceResolver: ActiveDeviceResolver
    /// Run before each command that changes playback.
    var onPlaybackStarting: @MainActor () -> Void = {}

    private let api: SpotifyAPI
    /// The app's own Up Next list, which holds songs queued here while a song plays (Spotify
    /// can't reorder its queue). Without one, as in most tests, songs go straight to Spotify.
    private let upNext: UpNext?
    /// Run after each command that changed playback; the app's makes Now Playing poll soon.
    private let onPlaybackChanged: @MainActor () -> Void
    private let confirmationTimer: MessageTimer
    private let errorTimer: MessageTimer
    private let logger = Logger(subsystem: "lyrics.app", category: "PlayService")

    /// Spotify plays at most this many URIs passed as a list, so longer lists are cut to a window
    /// around the starting track.
    nonisolated static let maxURIs = 100

    init(
        api: SpotifyAPI = .shared,
        deviceResolver: ActiveDeviceResolver? = nil,
        onPlaybackChanged: @escaping @MainActor () -> Void = { SpotifyPlayerService.shared.refreshSoon() },
        confirmationDuration: Duration = .seconds(2),
        errorDuration: Duration = .seconds(4),
        upNext: UpNext? = nil
    ) {
        self.api = api
        self.upNext = upNext
        self.deviceResolver = deviceResolver ?? NoActiveDeviceResolver()
        self.onPlaybackChanged = onPlaybackChanged
        confirmationTimer = MessageTimer(confirmationDuration)
        errorTimer = MessageTimer(errorDuration)
    }

    // MARK: Commands

    /// Plays a context (album, playlist, artist, show), from `offset` when given.
    func play(contextURI: String, offset: PlayOffset? = nil) async {
        await run("Play") { [api] device in
            try await api.play(contextURI: contextURI, offset: offset, deviceID: device)
        }
    }

    /// Plays a list of track or episode URIs, starting at `index`. For lists with no context
    /// URI, such as Liked Songs. Lists longer than `maxURIs` are cut to a window that starts a
    /// little before `index`.
    func play(trackURIs: [String], startingAt index: Int = 0) async {
        guard !trackURIs.isEmpty else { return }
        let (uris, start) = Self.window(of: trackURIs, around: index)
        await run("Play") { [api] device in
            try await api.play(uris: uris, offset: .position(start), deviceID: device)
        }
    }

    /// Queues a song, confirming with "Added to queue". While a song is loaded (or others are
    /// held) it goes in the app's Up Next list, where it can be moved until it's handed to
    /// Spotify; otherwise straight to Spotify. Returns whether it worked.
    @discardableResult
    func addToQueue(_ track: Track) async -> Bool {
        if let upNext, upNext.hold(track) {
            announce(confirmation: Self.addedToQueue)
            return true
        }
        return await sendToQueue(uri: track.playURI)
    }

    nonisolated static let addedToQueue = "Added to queue"

    /// Adds `uri` to the end of Spotify's queue, confirming with "Added to queue". For what the
    /// Up Next list can't hold (podcast episodes); songs go through `addToQueue(_:)`. Songs the
    /// list holds were queued first, so they go to Spotify before it: Spotify adds to the end of
    /// its queue, and this would otherwise play ahead of them. Returns whether it worked.
    @discardableResult
    func addToQueue(uri: String) async -> Bool {
        // Also when the last one is on its way, which this waits for. When they can't go yet
        // (offline, say, or before it's known who signed in), it goes on its own.
        if let upNext {
            await upNext.handOffAll()
        }
        return await sendToQueue(uri: uri)
    }

    private func sendToQueue(uri: String) async -> Bool {
        let added = await run("Add to queue", changesPlayback: false) { [api] device in
            try await api.addToQueue(uri: uri, deviceID: device)
        }
        if added {
            show(confirmation: Self.addedToQueue)
        }
        return added
    }

    /// Shows `message` in the same toast as playback's confirmations, for actions beside
    /// playback such as adding a song to Liked Songs.
    func announce(confirmation message: String) {
        errorMessage = nil
        show(confirmation: message)
    }

    /// Shows `message` in the same toast as playback's errors.
    func announce(error message: String) {
        confirmation = nil
        show(error: message)
    }

    func setShuffle(_ isOn: Bool) async {
        await run("Shuffle") { [api] device in
            try await api.setShuffle(isOn, deviceID: device)
        }
    }

    /// Turns shuffle on, then plays the context from a random spot, like a Shuffle button.
    func shuffle(contextURI: String) async {
        let (shuffled, device) = await runWithDevice("Shuffle") { [api] device in
            try await api.setShuffle(true, deviceID: device)
        }
        guard shuffled, errorMessage == nil else { return }
        await run("Play") { [api] retryDevice in
            try await api.play(contextURI: contextURI, deviceID: retryDevice ?? device)
        }
    }

    /// Turns shuffle on, then plays the list from a random track.
    func shuffle(trackURIs: [String]) async {
        guard !trackURIs.isEmpty else { return }
        let (shuffled, device) = await runWithDevice("Shuffle") { [api] device in
            try await api.setShuffle(true, deviceID: device)
        }
        guard shuffled, errorMessage == nil else { return }
        let (uris, start) = Self.window(of: trackURIs, around: Int.random(in: 0..<trackURIs.count))
        await run("Play") { [api] retryDevice in
            try await api.play(uris: uris, offset: .position(start), deviceID: retryDevice ?? device)
        }
    }

    // MARK: Running a command

    /// Runs `request`, retrying once on the device the resolver picks if Spotify has no active
    /// device. Returns whether it succeeded.
    @discardableResult
    private func run(
        _ name: String,
        changesPlayback: Bool = true,
        _ request: @escaping (_ deviceID: String?) async throws -> Void
    ) async -> Bool {
        await runWithDevice(name, changesPlayback: changesPlayback, request).succeeded
    }

    private func runWithDevice(
        _ name: String,
        changesPlayback: Bool = true,
        _ request: @escaping (_ deviceID: String?) async throws -> Void
    ) async -> (succeeded: Bool, deviceID: String?) {
        #if DEBUG
        if DemoSong.isActive {
            // The demo has no Spotify to tell.
            show(confirmation: "\(name) (demo)")
            return (true, nil)
        }
        #endif
        errorMessage = nil
        if changesPlayback { onPlaybackStarting() }
        var resolvedDevice: String?
        do {
            do {
                try await request(nil)
            } catch SpotifyAPIError.noActiveDevice {
                guard let device = await deviceResolver.resolveNoActiveDevice() else {
                    throw SpotifyAPIError.noActiveDevice
                }
                resolvedDevice = device
                try await request(device)
            }
            if changesPlayback {
                onPlaybackChanged()
            }
            return (true, resolvedDevice)
        } catch {
            logger.error("\(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            show(error: error.localizedDescription)
            return (false, resolvedDevice)
        }
    }

    /// At most `maxURIs` of `uris` holding `index`, starting a few before it so Previous works,
    /// and where `index` lands in that window.
    nonisolated static func window(of uris: [String], around index: Int) -> (uris: [String], start: Int) {
        let index = min(max(0, index), max(0, uris.count - 1))
        guard uris.count > maxURIs else { return (uris, index) }
        let lead = 10
        let first = min(max(0, index - lead), uris.count - maxURIs)
        return (Array(uris[first..<(first + maxURIs)]), index - first)
    }

    private func show(error message: String) {
        errorMessage = message
        errorTimer.shown(message) { [weak self] in self?.errorMessage = nil }
    }

    private func show(confirmation message: String) {
        confirmation = message
        confirmationTimer.shown(message) { [weak self] in self?.confirmation = nil }
    }
}
