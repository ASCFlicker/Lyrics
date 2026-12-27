import Foundation
import OSLog

/// Called when Spotify says there's no active device to play on. Feature 6 (Devices) provides
/// one that lists the devices, transfers playback or asks which to use; feature 7 wakes
/// Spotify on the iPhone. The default does nothing, so the call fails with "Open Spotify on a
/// device first".
@MainActor
protocol ActiveDeviceResolver: AnyObject {
    /// A device ID to retry the request on once, or `nil` to give up. `isWanted` goes false when
    /// the request has been overtaken, so playback isn't moved for it any more.
    func resolveNoActiveDevice(isWanted: @escaping @MainActor () -> Bool) async -> String?
}

/// Gives up straight away.
@MainActor
final class NoActiveDeviceResolver: ActiveDeviceResolver {
    func resolveNoActiveDevice(isWanted: @escaping @MainActor () -> Bool) async -> String? { nil }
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
        SpotifyPlayerService.shared.onResuming = { [weak service] in service?.wasOvertaken() }
        SpotifyPlayerService.shared.onPausing = { [weak service] in service?.wasPaused() }
        return service
    }()

    /// The last failure, for a short message on screen; cleared after a few seconds.
    @Published private(set) var errorMessage: String?
    /// A short confirmation, such as "Added to queue"; cleared after a few seconds.
    @Published private(set) var confirmation: String?
    private var undo: (@MainActor () -> Void)?
    /// The kept line that `confirmation` is about, to go to from there.
    private(set) var confirmedLine: KeptLine?

    /// Finds a device when none is active.
    var deviceResolver: ActiveDeviceResolver
    /// Run before each command that changes playback.
    var onPlaybackStarting: @MainActor () -> Void = {}
    /// Newer play requests supersede a pending device selection or context retry.
    private var playbackRequest = 0

    private let api: SpotifyAPI
    /// The app's own Up Next list, which holds songs queued here while a song plays (Spotify
    /// can't reorder its queue). Without one, as in most tests, songs go straight to Spotify.
    private let upNext: UpNext?
    /// Which sign-in this is, or `nil` when signed out: what one asked for isn't played for the next.
    private let currentSignIn: @MainActor () -> Int?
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
        upNext: UpNext? = nil,
        currentSignIn: @escaping @MainActor () -> Int? = { SpotifyAuthService.shared.currentSignIn }
    ) {
        self.api = api
        self.currentSignIn = currentSignIn
        self.upNext = upNext
        self.deviceResolver = deviceResolver ?? NoActiveDeviceResolver()
        self.onPlaybackChanged = onPlaybackChanged
        confirmationTimer = MessageTimer(confirmationDuration)
        errorTimer = MessageTimer(errorDuration)
    }

    func clearMessages() {
        errorMessage = nil
        confirmation = nil
    }

    /// Play was tapped on the player since the last command here, and nothing was playing to resume,
    /// so both are after a device. Only the newer one plays on it.
    func wasOvertaken() {
        playbackRequest += 1
    }

    /// Pause was tapped on the player. What's on its way to Spotify still gets there, but nothing more is
    /// sent that would play over it: songs still loading, or those to shuffle.
    func wasPaused() {
        pauses += 1
    }
    private var pauses = 0

    /// Before loading what's to be played, which takes a while: whether that's still wanted once it's there.
    func reserve() -> @MainActor () -> Bool {
        playbackRequest += 1
        onPlaybackStarting()
        return { [weak self, playbackRequest, pauses] in
            self?.playbackRequest == playbackRequest && self?.pauses == pauses
        }
    }

    /// Spotify has been asked for something else to play, and hasn't answered.
    var isStarting: Bool { requestsUnderway > 0 }
    private var requestsUnderway = 0

    // MARK: Commands

    /// Plays a context (album, playlist, artist, show), from `offset` when given, and that from
    /// `positionMs`. Returns whether it worked.
    @discardableResult
    func play(contextURI: String, offset: PlayOffset? = nil, positionMs: Int? = nil) async -> Bool {
        await run("Play") { [api] device in
            try await api.play(contextURI: contextURI, offset: offset, positionMs: positionMs, deviceID: device)
        }
    }

    /// Preserve the outcome of this specific command. A timeout can mean Spotify
    /// already started the song, so only a definite refusal warrants a retry.
    func playQueued(_ playback: QueuePlayback) async -> CommandOutcome {
        let signIn = currentSignIn()
        return await runWithDevice("Play") { [self] device in
            let number = playbackRequest
            let uri: String
            switch playback {
            case .track(let track):
                uri = track
            case .context(let context, let track):
                do {
                    try await api.play(contextURI: context, offset: .uri(track), deviceID: device)
                    return
                } catch where QueuePlayback.shouldFallBack(after: error) {
                    guard signIn == currentSignIn(), number == playbackRequest, !Task.isCancelled else {
                        throw CancellationError()
                    }
                    uri = track
                }
            }
            try await api.play(uris: [uri], offset: .position(0), deviceID: device)
        }.outcome
    }

    /// Plays a list of track or episode URIs, starting at `index`. For lists with no context
    /// URI, such as Liked Songs. Lists longer than `maxURIs` are cut to a window that starts a
    /// little before `index`. Returns whether it worked.
    @discardableResult
    func play(trackURIs: [String], startingAt index: Int = 0, positionMs: Int? = nil) async -> Bool {
        guard !trackURIs.isEmpty else { return false }
        let (uris, start) = Self.window(of: trackURIs, around: index)
        return await run("Play") { [api] device in
            try await api.play(uris: uris, offset: .position(start), positionMs: positionMs, deviceID: device)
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
            let signIn = currentSignIn()
            await upNext.handOffAll()
            guard signIn == currentSignIn() else { return false }
        }
        return await sendToQueue(uri: uri)
    }

    private func sendToQueue(uri: String) async -> Bool {
        let signIn = currentSignIn()
        let added = await run("Add to queue", changesPlayback: false) { [api] device in
            try await api.addToQueue(uri: uri, deviceID: device)
        }
        if added, signIn == currentSignIn() {
            show(confirmation: Self.addedToQueue)
        }
        return added
    }

    /// Shows `message` in the same toast as playback's confirmations, for actions beside
    /// playback such as adding a song to Liked Songs. With `undo`, it can be taken back from there.
    func announce(confirmation message: String, about line: KeptLine? = nil, undo: (@MainActor () -> Void)? = nil) {
        errorMessage = nil
        show(confirmation: message, about: line, undo: undo)
    }

    /// Takes back what `confirmation` says was done; nil where that can't be.
    var undoConfirmed: (() -> Void)? {
        guard confirmation != nil, let undo else { return nil }
        return { [weak self] in
            self?.confirmation = nil
            undo()
        }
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
        await shuffle { [api] device in
            try await api.play(contextURI: contextURI, deviceID: device)
        }
    }

    /// Turns shuffle on, then plays the list from a random track.
    func shuffle(trackURIs: [String]) async {
        guard !trackURIs.isEmpty else { return }
        let (uris, start) = Self.window(of: trackURIs, around: Int.random(in: 0..<trackURIs.count))
        await shuffle { [api] device in
            try await api.play(uris: uris, offset: .position(start), deviceID: device)
        }
    }

    /// Turns shuffle on, then runs `play`, unless something else was played or someone else
    /// signed in meanwhile.
    private func shuffle(thenPlay play: @escaping (_ deviceID: String?) async throws -> Void) async {
        let signIn = currentSignIn()
        var number = playbackRequest
        let pauses = pauses
        let (shuffled, device) = await runWithDevice("Shuffle") { [self] device in
            number = playbackRequest
            try await api.setShuffle(true, deviceID: device)
        }
        guard shuffled == .accepted, signIn == currentSignIn(), number == playbackRequest, pauses == self.pauses else { return }
        await run("Play") { retryDevice in
            try await play(retryDevice ?? device)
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
        await runWithDevice(name, changesPlayback: changesPlayback, request).outcome == .accepted
    }

    private func runWithDevice(
        _ name: String,
        changesPlayback: Bool = true,
        _ request: @escaping (_ deviceID: String?) async throws -> Void
    ) async -> (outcome: CommandOutcome, deviceID: String?) {
        #if DEBUG
        if DemoSong.isActive {
            // The demo has no Spotify to tell.
            show(confirmation: "\(name) (demo)")
            return (.accepted, nil)
        }
        #endif
        errorMessage = nil
        if changesPlayback {
            playbackRequest += 1
            requestsUnderway += 1
            onPlaybackStarting()
        }
        defer { if changesPlayback { requestsUnderway -= 1 } }
        let number = playbackRequest
        let signIn = currentSignIn()
        var isCurrent: Bool { signIn == currentSignIn() && (!changesPlayback || number == playbackRequest) }
        var resolvedDevice: String?
        do {
            do {
                try await SpotifyAPI.$expectedSignIn.withValue(signIn) { try await request(nil) }
            } catch SpotifyAPIError.noActiveDevice {
                guard isCurrent, !Task.isCancelled else { return (.dropped, nil) }
                let device = await deviceResolver.resolveNoActiveDevice { isCurrent }
                guard isCurrent, !Task.isCancelled else { return (.dropped, nil) }
                guard let device else { throw SpotifyAPIError.noActiveDevice }
                resolvedDevice = device
                try await SpotifyAPI.$expectedSignIn.withValue(signIn) { try await request(device) }
            }
            if changesPlayback, isCurrent { onPlaybackChanged() }
            return (.accepted, resolvedDevice)
        } catch {
            logger.error("\(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            if isCurrent, !error.isCancellation { show(error: error.localizedDescription) }
            // Thrown before anything is sent, or once Spotify has refused it.
            if error is CancellationError { return (.dropped, resolvedDevice) }
            let outcome: CommandOutcome = SpotifyPlayerService.wasNotCarriedOut(error) ? .refused : .unknown
            // It may be playing all the same.
            if changesPlayback, isCurrent, outcome == .unknown { onPlaybackChanged() }
            return (outcome, resolvedDevice)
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

    private func show(confirmation message: String, about line: KeptLine? = nil, undo: (@MainActor () -> Void)? = nil) {
        self.undo = undo
        confirmedLine = line
        confirmation = message
        confirmationTimer.shown(message, longer: undo == nil ? .zero : .seconds(3)) { [weak self] in self?.confirmation = nil }
    }
}
