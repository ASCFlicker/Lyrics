import Combine
import Foundation
import OSLog
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class SpotifyPlayerService: ObservableObject {
    static let shared = SpotifyPlayerService(auth: .shared)

    @Published private(set) var track: Track?
    @Published private(set) var progressMs: Int = 0
    @Published private(set) var isPlaying: Bool = false
    @Published var statusMessage: String?
    /// Display name of the signed-in Spotify account.
    @Published private(set) var accountName: String?
    /// Last failed playback command, cleared after a few seconds.
    @Published private(set) var commandError: String?
    /// Shuffle, repeat, the device and the context, from `GET /me/player`; `nil` while nothing plays.
    @Published private(set) var options: PlayerOptions?
    /// Spotify has answered a poll since sign-in, so `statusMessage` says what it reported rather
    /// than why it couldn't be asked.
    @Published private(set) var hasAnswered = false
    /// A podcast episode is playing: nothing with lyrics, but Spotify is playing, unlike when
    /// `track` is `nil` because nothing is loaded.
    @Published private(set) var isPlayingEpisode = false
    /// Sends for every poll applied, even one that changed nothing. Polls publish only what
    /// changed, so views aren't redrawn for nothing, but `UpNext` has to look at the position
    /// each time to hand a song over before the playing one ends.
    let polled = PassthroughSubject<Void, Never>()

    private let api: SpotifyAPI
    /// Run when Play goes looking for a device to resume on.
    var onResuming: @MainActor () -> Void = {}
    /// Run when Pause is tapped.
    var onPausing: @MainActor () -> Void = {}
    /// Finds a device to resume on when none is active; its argument is whether it may ask.
    private let resolveDevice: @MainActor (_ canAsk: Bool, _ isWanted: @escaping @MainActor () -> Bool) async -> String?
    private let upNext: @MainActor () -> UpNext
    /// Which sign-in this is, or `nil` when signed out. A command is only for the one it was
    /// made in.
    private let currentSignIn: @MainActor () -> Int?
    private let now: @MainActor () -> Date
    private let logger = Logger(subsystem: "lyrics.app", category: "SpotifyPlayer")
    private var pollTask: Task<Void, Never>?
    private var lastServerProgressMs: Int = 0
    /// When `lastServerProgressMs` was true: the middle of the poll that reported it, or when
    /// it was set here.
    private var lastServerFetchDate: Date = .distantPast
    private var lastIdleCheckDate: Date = .distantPast
    /// Bumped per playback command (and on stop) so polls that started before it are discarded.
    private var commandGeneration = 0
    /// Commands still waiting for Spotify to reflect them; until then polls would undo the
    /// optimistic state.
    private var pendingCommands = 0
    private var lanes = CommandLanes()
    /// A stopped session's in-flight work must never settle a later session's commands.
    private var commandSession = 0
    private var waitingForSkippedTrack = false
    /// Something was started outside these controls, and Spotify hasn't said since what's playing.
    private var isAwaitingStart = false
    var isSongChanging: Bool { skipUnderway != nil || waitingForSkippedTrack || isAwaitingStart }
    /// The skips on their way, ending with whether any may have left the song that was playing.
    /// One can take a moment (it first hands over a song from Up Next), and a Pause overtaking it
    /// would be undone by it, so Play, Pause, seeks and further skips wait for it.
    private var skipUnderway: Task<Bool, Never>?
    private var skipCount = 0
    /// How often each kind's waiting commands were dropped, so one waiting for a skip, which its
    /// lane counts as sent, is dropped too.
    private var dropCounts: [CommandLanes.Lane: Int] = [:]
    /// Bumped when a skip not sent yet no longer should be: something else is about to play.
    private var skipDrops = 0
    /// Play, Pause, seeks and skips on their way, and the settings changed (shuffle, repeat and
    /// volume), to put back the ones Spotify refuses.
    private var transport = CommandLedger<SongPosition>()
    private var settings = CommandLedger<PlayerOptions>()
    private var settingsCount = 0
    /// Numbers the commands in `transport`, so it's known whether one is still the newest.
    private var transportGeneration = 0
    /// Whether Spotify last accepted a Play or a Pause; `nil` when one of them failed since, or
    /// something else may have started playing.
    private var acceptedPlaying: Bool?
    /// Bumped by what starts playback by other means: a skip, or an album started elsewhere in
    /// the app.
    private var playbackStarts = 0
    /// Sends once Spotify has turned shuffle on or off as asked here, which changes what comes
    /// next. (`options` changes at the tap, before Spotify knows.)
    let shuffleApplied = PassthroughSubject<Void, Never>()
    private let errorTimer = MessageTimer()
    /// Numbers the polls as they're sent. One may be sent beside the loop's (after a command, or
    /// on coming back), and the answer to an earlier one mustn't replace a later one's.
    private var pollCount = 0
    private var lastAnsweredPoll = 0
    private var lastPollDate: Date = .distantPast
    /// Since when nothing has been playing; `nil` while something is.
    private var quietSince: Date?
    /// When Spotify first reported the current song paused; `nil` while it plays.
    private var pausedSince: Date?
    /// The sign-in `accountName` was last fetched for; a new sign-in may be another account.
    private var accountSignIn: Int?
    private var accountID: String?
    private var lastAccountFetchDate: Date = .distantPast
    /// When the last seek was sent. Spotify takes a moment to apply one, and meanwhile still
    /// reports the old position.
    private var seekedAt: Date?
    /// When the app last came on screen; nil while it's in the background.
    private var onScreenSince: Date? = .distantPast
    /// When the app went to the background, kept until a poll sent after it came back answers
    /// (or a command sets the position).
    /// The app plays no audio, so iOS suspends it soon after it leaves the screen, and Spotify's
    /// position is only known up to then.
    private var backgroundedAt: Date?
    /// The app is off screen (iOS) or its window can't be seen (Mac).
    @Published private(set) var isInBackground = false
    #if os(macOS)
    /// The app's own window can't be seen, though the floating lyrics may be.
    @Published private var isMainWindowOutOfSight = false
    #endif
    /// Whether nobody can see the app's own window, where the device button is and the device
    /// picker would open.
    var isOutOfSight: Bool {
        #if os(macOS)
        isInBackground || isMainWindowOutOfSight
        #else
        isInBackground
        #endif
    }
    /// The iPhone or iPad is locked, so not even the floating lyrics can be seen. (Known only
    /// with a passcode set, as this is when iOS locks protected files.)
    @Published private(set) var isScreenLocked = false
    /// The Mac is asleep, or about to be.
    private var isAsleep = false
    /// Set while something shows the lyrics off screen (the iPhone's Picture in Picture window),
    /// which keeps the app running: polling then carries on in the background, so the lyrics
    /// stay in step with Spotify.
    var keepsPollingInBackground = false {
        didSet { updateLiveness() }
    }
    /// Set while the app holds songs in its Up Next list (`UpNext`), to hand the next to Spotify
    /// before the playing song ends. A Mac app keeps running with its window out of sight, so it
    /// keeps polling then, even while nothing is loaded, as that's how it learns a song is again;
    /// iOS suspends an app off screen anyway, and `UpNext` hands the next song over as the app
    /// leaves instead.
    var keepsPollingForUpNext = false {
        didSet { updateLiveness() }
    }
    /// Whether the app is keeping up with Spotify: on screen, or kept running off screen.
    @Published private(set) var isLive = true
    /// Never removed, as this service lasts as long as the app.
    private var lifecycleObservers: [any NSObjectProtocol] = []

    /// How long a paused song stays up, counted from the pause, even after Spotify stops
    /// reporting it (which it does once the paused player goes idle), so its lyrics can be read.
    private static var pausedHold: TimeInterval {
        #if DEBUG
        if DemoSong.isActive { return DemoSong.pausedHold }
        #endif
        return 5 * 60
    }

    /// Tests pass stubs, and don't follow whether the app hosting them can be seen; the app
    /// uses `shared`.
    init(
        api: SpotifyAPI = .shared,
        auth: SpotifyAuthService,
        followsAppVisibility: Bool = true,
        resolveDevice: @escaping @MainActor (_ canAsk: Bool, _ isWanted: @escaping @MainActor () -> Bool) async -> String? = {
            await ConnectDeviceResolver.shared.resolveNoActiveDevice(canAsk: $0, isWanted: $1)
        },
        upNext: @escaping @MainActor () -> UpNext = { .shared },
        currentSignIn: (@MainActor () -> Int?)? = nil,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.api = api
        self.resolveDevice = resolveDevice
        self.upNext = upNext
        self.currentSignIn = currentSignIn ?? { auth.currentSignIn }
        self.now = now
        guard followsAppVisibility else { return }
        let center = NotificationCenter.default
        #if os(macOS)
        // A Mac app isn't suspended off screen, but it stops polling while its window can't be
        // seen (minimized, hidden, covered, or the screen locked), as the iOS app does.
        lifecycleObservers = [
            center.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // By whether it was seen, not whether it polls: it may poll out of sight.
                    let isVisible = NSApp.occlusionState.contains(.visible)
                    if isVisible, self.isInBackground {
                        self.appWillEnterForeground()
                    } else if !isVisible, !self.isInBackground {
                        self.appDidEnterBackground()
                    }
                }
            },
            // The app's own notification doesn't come while the floating lyrics are in sight.
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    let isOutOfSight = !MainWindow.isInSight
                    guard let self, self.isMainWindowOutOfSight != isOutOfSight else { return }
                    self.isMainWindowOutOfSight = isOutOfSight
                }
            },
            // Asleep, it can't keep up even for Up Next: the position is unknown until a poll
            // after waking.
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.macSleepChanged(isAsleep: true) }
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.macSleepChanged(isAsleep: false) }
            }
        ]
        #else
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appDidEnterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appWillEnterForeground() }
            },
            center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screenLockChanged(isLocked: true) }
            },
            center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screenLockChanged(isLocked: false) }
            }
        ]
        #endif
    }

    func start() {
        guard pollTask == nil else { return }
        #if DEBUG
        if DemoSong.isActive {
            startDemo()
            return
        }
        #endif
        #if os(macOS)
        checkVisibilityAfterLaunch()
        #endif
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollIfDue()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    #if os(macOS)
    /// An app opened hidden, or behind the lock screen, is never told that it can't be seen, so
    /// this looks once its window has had time to show.
    private func checkVisibilityAfterLaunch() {
        guard !lifecycleObservers.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !self.isInBackground, !NSApp.occlusionState.contains(.visible) else { return }
            self.appDidEnterBackground()
        }
    }
    #endif

    /// Signing in again can replace a live session without a logout first.
    func signInChanged() {
        let wasPolling = pollTask != nil
        stop()
        if wasPolling { start() }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        // Logout stops polling, so forget the account and its song here; the next sign-in may be
        // someone else, who would otherwise see a recently paused song for the rest of its hold.
        commandGeneration += 1
        transportGeneration += 1
        commandSession += 1
        lanes.dropAllWaiting()
        lanes = CommandLanes()
        pendingCommands = 0
        waitingForSkippedTrack = false
        isAwaitingStart = false
        lastPollDate = .distantPast
        lastIdleCheckDate = .distantPast
        skipDrops += 1
        skipCount += 1
        skipUnderway = nil
        transport.forget()
        settings.forget()
        playbackStarts += 1
        acceptedPlaying = nil
        accountName = nil
        accountSignIn = nil
        accountID = nil
        hasAnswered = false
        quietSince = nil
        statusMessage = nil
        commandError = nil
        isPlayingEpisode = false
        options = nil
        isPlaying = false
        pausedSince = nil
        seekedAt = nil
        backgroundedAt = nil
        freezeProgress(at: 0)
        track = nil
    }

    /// Wall-position interpolated progress between polls.
    var interpolatedProgressMs: Int {
        progress(at: now(), durationMs: track?.durationMs)
    }

    /// Interpolated progress clamped to `durationMs`, used when switching to a new track before `track` finishes assigning.
    func progressMs(clampedTo durationMs: Int?) -> Int {
        progress(at: now(), durationMs: durationMs)
    }

    /// The position in milliseconds at `date`, counted on from the last known one while playing.
    private func progress(at date: Date, durationMs: Int? = nil) -> Int {
        position.position(at: date, durationMs: durationMs ?? track?.durationMs)
    }

    private var position: SongPosition {
        get {
            SongPosition(
                isPlaying: isPlaying,
                positionMs: isPlaying ? lastServerProgressMs : progressMs,
                date: lastServerFetchDate,
                backgroundedAt: backgroundedAt
            )
        }
        set {
            progressMs = newValue.positionMs
            lastServerProgressMs = newValue.positionMs
            lastServerFetchDate = newValue.date
            backgroundedAt = newValue.backgroundedAt
            // Last, so whoever follows it already sees where the song stopped.
            isPlaying = newValue.isPlaying
        }
    }

    // MARK: App lifecycle

    private func appDidEnterBackground() {
        isInBackground = true
        updateLiveness()
    }

    private func appWillEnterForeground() {
        isInBackground = false
        let wasLive = isLive
        updateLiveness()
        if wasLive { catchUp() }
    }

    private func screenLockChanged(isLocked: Bool) {
        isScreenLocked = isLocked
        if !isLocked, isLive { catchUp() }
    }

    private func macSleepChanged(isAsleep: Bool) {
        self.isAsleep = isAsleep
        updateLiveness()
    }

    /// Polls now rather than when the next is due, which out of sight can be a while.
    private func catchUp() {
        guard pollTask != nil, !isDemo else { return }
        Task { await pollOnce() }
    }

    private var isDemo: Bool {
        #if DEBUG
        DemoSong.isActive
        #else
        false
        #endif
    }

    /// Polls while the app is on screen, or off screen while something keeps it running.
    private func updateLiveness() {
        let isLive = Self.isLive(
            inBackground: isInBackground,
            keepsPollingInBackground: keepsPollingInBackground,
            holdsUpNext: keepsPollingForUpNext,
            isAsleep: isAsleep
        )
        if self.isLive != isLive {
            self.isLive = isLive
        }
        if isLive, onScreenSince == nil {
            becameLive()
        } else if !isLive, onScreenSince != nil {
            wentAway()
        }
    }

    /// Whether to poll: on screen, while something shows the lyrics off screen, and on the Mac
    /// while Up Next holds songs to hand over. Never while the Mac sleeps.
    nonisolated static func isLive(
        inBackground: Bool,
        keepsPollingInBackground: Bool,
        holdsUpNext: Bool,
        isAsleep: Bool = false,
        isMac: Bool = isMacApp
    ) -> Bool {
        !isAsleep && (!inBackground || keepsPollingInBackground || (isMac && holdsUpNext))
    }

    /// The least time between polls; 0 polls every second. Slower out of sight, where only Up
    /// Next or the next look at the floating lyrics needs the answers. `isSeen` is whether the
    /// floating lyrics can be seen meanwhile, and `quietFor` how long nothing has been playing.
    /// A song to hand over goes 20 seconds before the playing one ends (`UpNext.handOffLeadMs`),
    /// so 5 seconds leaves room for a failed poll.
    nonisolated static func pollInterval(
        inBackground: Bool,
        isSeen: Bool,
        holdsUpNext: Bool,
        isPlaying: Bool,
        quietFor: TimeInterval
    ) -> TimeInterval {
        guard inBackground else { return 0 }
        if isPlaying {
            return isSeen ? 0 : holdsUpNext ? 5 : 15
        }
        if isSeen { return 5 }
        return quietFor < 600 ? 10 : 60
    }

    nonisolated static var isMacApp: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private func wentAway() {
        #if DEBUG
        // The demo's song plays on while the app is away, as Spotify's would.
        if DemoSong.isActive { return }
        #endif
        onScreenSince = nil
        // If no poll has answered since an earlier trip, the position is still only known up to then.
        if backgroundedAt == nil {
            backgroundedAt = Date()
        }
    }

    private func becameLive() {
        #if DEBUG
        if DemoSong.isActive { return }
        #endif
        onScreenSince = Date()
        // Catch up now rather than at the next poll, up to a second away.
        if pollTask != nil {
            Task { await pollOnce() }
        }
    }

    // MARK: Playback control

    /// Shows a command that changes what plays or where as done, and sends it. If Spotify refuses
    /// it, the song goes back to where it is without it, counting on if it's playing.
    @discardableResult
    private func sendTransport(
        in lane: CommandLanes.Lane?,
        recover: (@MainActor (Error) -> Bool)? = nil,
        change: ((inout SongPosition) -> Void)? = nil,
        _ command: @escaping @MainActor () async throws -> Void
    ) -> Task<CommandOutcome, Never>? {
        transportGeneration += 1
        let id = transportGeneration
        let trackID = track?.id
        transport.send(id, in: lane, shown: position, change: change ?? { _ in })
        change?(&position)
        return send(in: lane, ended: { [weak self] outcome in
            guard let self, var known = transport.end(id, outcome), track?.id == trackID else { return }
            // Left meanwhile: it's only known up to then.
            known.backgroundedAt = known.backgroundedAt ?? backgroundedAt
            position = known
        }, recover: recover, command)
    }

    func togglePlayPause() {
        let shouldPlay = !isPlaying
        let now = Date()
        let durationMs = track?.durationMs
        // Where a seek just before this put it, which an idle player refuses as well.
        let positionMs = position.position(at: now, durationMs: durationMs)
        let waits = lanes.isBusy(.playPause)
        let starts = playbackStarts
        let drops = skipDrops
        if !shouldPlay { onPausing() }
        sendTransport(
            in: .playPause,
            recover: { [weak self, generation = transportGeneration + 1] error in
                // Spotify's player went idle (paused a while ago, say): find a device to resume on.
                guard let self, shouldPlay, error as? SpotifyAPIError == .noActiveDevice else { return false }
                guard transportGeneration == generation, skipDrops == drops else { return true }
                return resumeOnAnotherDevice(at: positionMs)
            },
            change: { $0.set(isPlaying: shouldPlay, positionMs: $0.position(at: now, durationMs: durationMs), at: now) }
        ) { [weak self, api] in
            // Pause, Play, Pause in quick succession: Play was never sent, and Spotify refuses to
            // pause what's paused.
            if waits, self?.acceptedPlaying == shouldPlay { return }
            self?.acceptedPlaying = nil
            shouldPlay ? try await api.play() : try await api.pause()
            if self?.playbackStarts == starts { self?.acceptedPlaying = shouldPlay }
        }
    }

    /// Resumes the song on a device found by the resolver: the only one there is, or the one
    /// picked. Runs outside the command that failed, since commands hold back the polls and
    /// picking can take a while. Tapping Play again meanwhile takes over from the first tap, and
    /// the resolver has them share one look. Returns `false` with no song to resume.
    private func resumeOnAnotherDevice(at positionMs: Int) -> Bool {
        guard let track else { return false }
        onResuming()
        // The song as it is now: Spotify may stop reporting it while a device is picked.
        let context = options?.context
        let canAsk = !isOutOfSight
        let signIn = currentSignIn()
        let generation = transportGeneration
        let drops = skipDrops
        Task { [self] in
            let isWanted: @MainActor () -> Bool = { [self] in
                signIn == currentSignIn() && generation == transportGeneration && drops == skipDrops
                    && (self.track == nil || self.track?.id == track.id)
            }
            guard isWanted() else { return }
            let device = await resolveDevice(canAsk, isWanted)
            guard isWanted() else { return }
            guard let device else {
                showCommandError(SpotifyAPIError.noActiveDevice.localizedDescription)
                return
            }
            let now = Date()
            // Shown playing already if it's still the song that's up.
            let change: ((inout SongPosition) -> Void)? = self.track?.id == track.id && !isPlaying
                ? { $0.set(isPlaying: true, positionMs: positionMs, at: now) }
                : nil
            let starts = playbackStarts
            sendTransport(in: .playPause, change: change) { [weak self, api] in
                self?.acceptedPlaying = nil
                try await Self.resume(track, context: context, at: positionMs, on: device, api: api) {
                    self?.currentSignIn() == signIn && self?.skipDrops == drops
                        && self?.transportGeneration == generation + 1
                }
                if self?.playbackStarts == starts { self?.acceptedPlaying = true }
            }
        }
        return true
    }

    /// Plays `track` from `positionMs` on `device`, in the album or playlist it was playing from
    /// where Spotify can start one at a song. A device that was idle may have nothing, or
    /// something else, to resume. Local files can't be started by their address, so for those
    /// Spotify is asked to resume whatever it has.
    static func resume(
        _ track: Track,
        context: PlaybackContext?,
        at positionMs: Int,
        on device: String,
        api: SpotifyAPI,
        isCurrent: () -> Bool = { true }
    ) async throws {
        switch QueuePlayback.forQueued(track, context: context) {
        case .track(let uri) where uri.hasPrefix("spotify:local:"):
            try await api.play(deviceID: device)
        case .track(let uri):
            try await api.play(uris: [uri], positionMs: positionMs, deviceID: device)
        case .context(let contextURI, let uri):
            do {
                try await api.play(contextURI: contextURI, offset: .uri(uri), positionMs: positionMs, deviceID: device)
            } catch where QueuePlayback.shouldFallBack(after: error) {
                // The song isn't in the playlist (it was queued by hand, say).
                guard isCurrent() else { throw CommandDropped() }
                try await api.play(uris: [uri], positionMs: positionMs, deviceID: device)
            }
        }
    }

    /// Sends a skip, once any before it has ended. Anything still waiting to be sent was for the
    /// song it leaves: a seek would land in the next one. `command` calls what it's passed before
    /// the skip itself if it did something else first, to stop if the skip is no longer wanted.
    private func skip(_ command: @escaping @MainActor (_ checkWanted: @MainActor () throws -> Void) async throws -> Void) {
        seekedAt = nil
        playbackStarts += 1
        acceptedPlaying = nil
        // Before what waited is dropped, so there's a skip to be refused, which puts back what
        // was shown for them.
        let previous = skipUnderway
        let signIn = currentSignIn()
        let drops = skipDrops
        // Dropping a queued Play must not make the next tap a Play when the user
        // already resumed and then skipped. Record that intent for any rollback.
        let wasPlaying = isPlaying
        let sent = sendTransport(in: nil, change: { state in
            if wasPlaying { state.isPlaying = true }
        }) { [self] in
            let checkWanted: @MainActor () throws -> Void = { [self] in
                guard signIn == currentSignIn(), drops == skipDrops else { throw CommandDropped() }
            }
            _ = await previous?.value
            try checkWanted()
            try await command(checkWanted)
        }
        if let sent {
            skipCount += 1
            let number = skipCount
            skipUnderway = Task {
                let leftBefore = await previous?.value ?? false
                let outcome = await sent.value
                let left = leftBefore || outcome == .accepted || outcome == .unknown
                if skipCount == number {
                    skipUnderway = nil
                    if left { waitingForSkippedTrack = true }
                }
                return left
            }
        }
        dropWaiting(in: [.seek, .playPause])
    }

    /// Drops the commands of these kinds not sent yet, whether they wait for one before them or
    /// for a skip.
    private func dropWaiting(in kinds: Set<CommandLanes.Lane>) {
        for kind in kinds { dropCounts[kind, default: 0] += 1 }
        lanes.dropWaiting(in: kinds)
    }

    func skipToNext() {
        let upNext = self.upNext()
        #if DEBUG
        if DemoSong.isActive {
            // The demo can't skip, but the song the skip would play leaves Up Next.
            Task { await upNext.handOffBeforeSkipping() }
        }
        #endif
        skip { [api] checkWanted in
            // A song queued in the app hasn't gone to Spotify yet; give it over first, so the
            // skip lands on it, and give Spotify a moment, as it doesn't promise to apply a
            // queue request before a skip sent after it.
            if await upNext.handOffBeforeSkipping() {
                try? await Task.sleep(for: .milliseconds(300))
            }
            // An album may have been started meanwhile, or another account signed in.
            try checkWanted()
            try await api.next()
        }
    }

    /// Restarts the song unless it just started, like most players.
    func skipToPrevious() {
        if skipUnderway == nil, !waitingForSkippedTrack, interpolatedProgressMs > 3000 {
            seek(to: 0)
        } else {
            skip { [api] _ in try await api.previous() }
        }
    }

    func seek(to positionMs: Int) {
        guard !waitingForSkippedTrack else { return }
        let clamped = max(0, min(positionMs, track?.durationMs ?? positionMs))
        let now = Date()
        seekedAt = now
        sendTransport(in: .seek, change: { $0.set(positionMs: clamped, at: now) }) { [api] in
            try await api.seek(to: clamped)
        }
    }

    func setShuffle(_ isOn: Bool) {
        change(\.shuffle, to: isOn, in: .shuffle, ended: { [weak self] outcome in
            // Without an answer it may have been.
            if outcome == .accepted || outcome == .unknown { self?.shuffleApplied.send() }
        }) { [api] in
            try await api.setShuffle(isOn)
        }
    }

    /// Off, then the whole album or playlist, then this song, then off again.
    func cycleRepeat() {
        guard let mode = options?.repeatMode.next else { return }
        change(\.repeatMode, to: mode, in: .repeatMode) { [api] in try await api.setRepeat(mode) }
    }

    /// Sets the device's volume, 0 to 100. Callers throttle drags.
    func setVolume(_ percent: Int) {
        guard options?.canSetVolume == true else { return }
        let percent = min(100, max(0, percent))
        change(\.volumePercent, to: percent, in: .volume) { [api] in try await api.setVolume(percent) }
    }

    /// Shows a setting's new value at once and tells Spotify. If Spotify refuses, what it still
    /// has is put back, unless a newer change to it is on its way.
    private func change<Value>(
        _ setting: WritableKeyPath<PlayerOptions, Value>,
        to value: Value,
        in lane: CommandLanes.Lane,
        ended: ((CommandOutcome) -> Void)? = nil,
        _ command: @escaping @MainActor () async throws -> Void
    ) {
        guard let shown = options else { return }
        settingsCount += 1
        let id = settingsCount
        settings.send(id, in: lane, shown: shown) { $0[keyPath: setting] = value }
        options?[keyPath: setting] = value
        send(in: lane, ended: { [weak self] outcome in
            if let self, let known = settings.end(id, outcome) {
                options?[keyPath: setting] = known[keyPath: setting]
            }
            ended?(outcome)
        }, command)
    }

    /// Something else is about to be started outside these controls (`PlayService`): a Play,
    /// Pause or skip still waiting was for what's playing now.
    func willStartPlayback() {
        dropWaiting(in: [.playPause, .seek])
        seekedAt = nil
        skipDrops += 1
    }

    /// Playback was changed outside these controls (`PlayService` started an album, say), so
    /// polls already in flight are stale; polls again once Spotify has had a moment to apply it.
    func refreshSoon() {
        #if DEBUG
        if DemoSong.isActive { return }
        #endif
        guard pollTask != nil else { return }
        seekedAt = nil
        isAwaitingStart = true
        playbackStarts += 1
        acceptedPlaying = nil
        dropWaiting(in: [.seek])
        transport.forget()
        send {}
    }

    /// The position is known as of now, so it counts on from here rather than waiting for a poll.
    private func freezeProgress(at positionMs: Int) {
        position.set(positionMs: positionMs, at: Date())
    }

    /// Runs `command`, in order with the others in `lane`, and tells `ended` how it went, to put
    /// back what was shown for it if Spotify refused; the polls would too, but they may be failing
    /// for the same reason. `recover` may take the failure on instead of it being shown. Returns
    /// a command without a lane, which nothing keeps from being sent at once.
    @discardableResult
    private func send(
        in lane: CommandLanes.Lane? = nil,
        ended: (@MainActor (CommandOutcome) -> Void)? = nil,
        recover: (@MainActor (Error) -> Bool)? = nil,
        _ command: @escaping @MainActor () async throws -> Void
    ) -> Task<CommandOutcome, Never>? {
        #if DEBUG
        // The demo already applied the command locally; there's no Spotify to tell.
        if DemoSong.isActive {
            ended?(.accepted)
            return nil
        }
        #endif
        commandGeneration += 1
        pendingCommands += 1
        commandError = nil
        // After a logout or another sign-in, a command made before it isn't for the account there
        // now, so it isn't sent, nor is its outcome shown.
        let signIn = currentSignIn()
        let session = commandSession
        let seek = lane == .seek ? seekedAt : nil
        let skip = lane == .playPause || lane == .seek ? skipUnderway : nil
        let drops = lane.flatMap { dropCounts[$0] }
        let run: @MainActor () async -> CommandOutcome = { [self] in
            var outcome = CommandOutcome.accepted
            do {
                if let skip {
                    let leftSong = await skip.value
                    // A seek was for the song still shown then, which the skip left.
                    guard drops == lane.flatMap({ dropCounts[$0] }), !(lane == .seek && leftSong) else {
                        throw CommandDropped()
                    }
                }
                guard session == commandSession, signIn == currentSignIn() else { throw CommandDropped() }
                try await SpotifyAPI.$expectedSignIn.withValue(signIn) { try await command() }
                guard session == commandSession else { return .dropped }
                if signIn != currentSignIn() { outcome = .dropped }
                ended?(outcome)
            } catch {
                guard session == commandSession else { return .dropped }
                if let seek, seekedAt == seek { seekedAt = nil }
                if error is CommandDropped || signIn != currentSignIn() {
                    outcome = .dropped
                    ended?(outcome)
                } else {
                    logger.error("Playback command failed: \(error.localizedDescription, privacy: .public)")
                    outcome = Self.wasNotCarriedOut(error) ? .refused : .unknown
                    ended?(outcome)
                    if recover?(error) != true {
                        showCommandError(error.localizedDescription)
                    }
                }
            }
            Task { await commandEnded(session: session) }
            return outcome
        }
        if let lane {
            lanes.run(in: lane, dropped: { [self] in
                pendingCommands -= 1
                ended?(.dropped)
            }, { _ = await run() })
            return nil
        }
        return Task { await run() }
    }

    /// Thrown by a command that turned out not to be wanted any more before it was sent.
    private struct CommandDropped: Error {}

    private func commandEnded(session: Int) async {
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard session == commandSession else { return }
        pendingCommands -= 1
        // Once every command is in, sync with Spotify's real state (also reverts the
        // optimistic one if a command failed).
        if pendingCommands == 0 {
            await pollOnce()
        }
    }

    /// Whether `error` means Spotify didn't do what was asked: it refused, or the request never
    /// got there. After a timeout or a dropped connection it may have.
    nonisolated static func wasNotCarriedOut(_ error: Error) -> Bool {
        switch error {
        case SpotifyAPIError.badResponse: return false
        case SpotifyAPIError.server(let status, _): return status < 500
        case is SpotifyAPIError, is AuthError: return true
        case let error as URLError:
            return [
                .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost,
                .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed
            ].contains(error.code)
        default: return false
        }
    }

    private func showCommandError(_ message: String) {
        commandError = message
        errorTimer.shown(message) { [weak self] in self?.commandError = nil }
    }

    #if DEBUG
    /// Plays `DemoSong` on a local position, looping at the end, instead of polling Spotify. Each
    /// second it reports the song the way a poll would, and like Spotify it stops reporting the
    /// song once it has been paused for a while. Once the app's hold has ended and "Nothing
    /// playing" has shown for a while, the song starts again from the beginning.
    private func startDemo() {
        accountName = "Demo"
        hasAnswered = true
        isPlaying = true
        options = PlayerOptions(device: PlayerDevice(id: nil, name: "Demo", type: "Smartphone", volumePercent: 60, supportsVolume: true))
        freezeProgress(at: 0)
        pollTask = Task { [weak self] in
            var pausedAt: Date?
            // When the app started showing "Nothing playing".
            var idleSince: Date?
            while !Task.isCancelled {
                guard let self else { return }
                if let idleSince, Date().timeIntervalSince(idleSince) >= DemoSong.restartsAfter {
                    // Start over, so the whole cycle can be watched again without relaunching.
                    self.isPlaying = true
                    self.freezeProgress(at: 0)
                }
                pausedAt = self.isPlaying ? nil : (pausedAt ?? Date())
                let dropped = pausedAt.map { Date().timeIntervalSince($0) >= DemoSong.dropsPausedAfter } ?? false
                let progress = self.interpolatedProgressMs
                await self.apply(dropped ? nil : CurrentlyPlaying(
                    isPlaying: self.isPlaying,
                    progressMs: progress >= DemoSong.track.durationMs ? 0 : progress,
                    item: DemoSong.track,
                    timestamp: nil
                ), polledAt: Date())
                idleSince = self.track == nil ? (idleSince ?? Date()) : nil
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
    #endif

    // MARK: Polling

    /// Polls, unless the app is out of sight and one a moment ago will do (`pollInterval`).
    private func pollIfDue() async {
        let interval = Self.pollInterval(
            inBackground: isInBackground,
            isSeen: keepsPollingInBackground && !isScreenLocked,
            holdsUpNext: keepsPollingForUpNext,
            isPlaying: isPlaying,
            quietFor: quietSince.map { Date().timeIntervalSince($0) } ?? 0
        )
        guard Date().timeIntervalSince(lastPollDate) >= interval else { return }
        await pollOnce()
    }

    /// Internal for tests, which poll by hand.
    func pollOnce() async {
        lastPollDate = Date()
        guard let signIn = currentSignIn() else {
            setIfChanged(\.isPlayingEpisode, to: false)
            setIfChanged(\.track, to: nil)
            setIfChanged(\.options, to: nil)
            setIfChanged(\.isPlaying, to: false)
            setIfChanged(\.progressMs, to: 0)
            setIfChanged(\.accountName, to: nil)
            polled.send()
            return
        }
        // iOS soon suspends the app off screen; the poll when it comes back catches up.
        guard let shownSince = onScreenSince else { return }

        let session = commandSession
        // Fetched again after every sign-in, and at most every 30 s while it fails (e.g. the 403
        // for accounts missing from the app's user list), so it doesn't double the request rate.
        if accountSignIn != signIn || (accountName == nil && Date().timeIntervalSince(lastAccountFetchDate) >= 30) {
            let isNewSignIn = accountSignIn != nil && accountSignIn != signIn
            accountSignIn = signIn
            lastAccountFetchDate = Date()
            var user: SpotifyUser?
            var failure: Error?
            do {
                user = try await api.currentUser()
            } catch {
                failure = error
            }
            // A logout or another sign-in while this was in flight makes the answer stale.
            guard session == commandSession, !Task.isCancelled else { return }
            if signIn == currentSignIn() {
                accountName = user.map { $0.displayName ?? $0.id }
                if isNewSignIn, user == nil || user?.id != accountID {
                    // Signed in again, as someone else for all the app knows: a paused song that
                    // Spotify has stopped reporting was the earlier account's.
                    pausedSince = nil
                }
                accountID = user?.id ?? (isNewSignIn ? nil : accountID)
            }
            // The session ended meanwhile, which the sign-in page says, or someone else signed
            // in, whom the next poll is for.
            guard signIn == currentSignIn() else { return }
            if let failure, failure is AuthError || failure is URLError {
                // Spotify can't be reached or won't give a token, so there's no use in asking for
                // the player too: with a stalled network that would take as long again.
                guard !failure.isCancellation, !Task.isCancelled, onScreenSince == shownSince else { return }
                statusMessage = failure.localizedDescription
                return
            }
        }

        guard pendingCommands == 0 else { return }
        let generation = commandGeneration
        pollCount += 1
        let number = pollCount
        let sentAt = now()

        do {
            // `/me/player` answers what `currently-playing` does plus shuffle, repeat and the
            // device, so the controls cost no extra requests.
            let state = try await api.playbackState()
            let receivedAt = now()
            let isCurrent: () -> Bool = { [weak self] in
                guard let self else { return false }
                return generation == self.commandGeneration
                    && self.pendingCommands == 0
                    && self.lastAnsweredPoll <= number
                    && self.onScreenSince == shownSince
                    && self.currentSignIn() == signIn
            }
            // A command (or logout) happened while this request was in flight, so its answer is
            // stale. So is one to a request sent before the app last came on screen, which may
            // have waited out a suspension, or before one that has answered already.
            guard isCurrent() else { return }
            lastAnsweredPoll = number
            backgroundedAt = nil
            waitingForSkippedTrack = false
            isAwaitingStart = false
            // The position was true somewhere between sending and receiving; the middle is the best guess.
            await apply(
                state?.nowPlaying,
                polledAt: sentAt.addingTimeInterval(receivedAt.timeIntervalSince(sentAt) / 2),
                isCurrent: isCurrent
            )
            guard isCurrent() else { return }
            setIfChanged(\.options, to: Self.options(from: state, keeping: options, showingSong: track != nil))
        } catch {
            // Includes the cancellation from a logout, which shouldn't greet the next sign-in, and
            // requests cut off by a suspension.
            guard !error.isCancellation, !Task.isCancelled, generation == commandGeneration,
                  onScreenSince == shownSince, lastAnsweredPoll < number,
                  signIn == currentSignIn()
            else { return }
            logger.error("Player state failed: \(error.localizedDescription, privacy: .public)")
            setIfChanged(\.statusMessage, to: error.localizedDescription)
            // The song is counted on while Spotify can't be reached, so it can still near its end.
            polled.send()
        }
    }

    /// Assigning a `@Published` property redraws the views following the player even when the
    /// value is the same.
    private func setIfChanged<Value: Equatable>(_ property: ReferenceWritableKeyPath<SpotifyPlayerService, Value>, to value: Value) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    /// The settings to show after a poll. While a recently paused song stays up after Spotify
    /// stops reporting it, so do its settings.
    static func options(from state: PlaybackState?, keeping current: PlayerOptions?, showingSong: Bool) -> PlayerOptions? {
        if let state {
            return state.options
        }
        return showingSong ? current : nil
    }

    /// Shows what Spotify reports, except that a recently paused song stays up after Spotify
    /// stops reporting it. `polledAt` is when the reported position was true.
    private func apply(_ playing: CurrentlyPlaying?, polledAt: Date, isCurrent: @escaping () -> Bool = { true }) async {
        // A podcast or ad also comes without an item, but reports itself playing, which ends the hold.
        if playing?.item == nil, playing?.isPlaying != true, track != nil, let pausedSince,
           Date().timeIntervalSince(pausedSince) < Self.pausedHold {
            // Keep the song where it stopped, undoing a play command that had no player to reach.
            if isPlaying || progressMs != lastServerProgressMs {
                isPlaying = false
                freezeProgress(at: lastServerProgressMs)
            }
            polled.send()
            return
        }

        let polledMs = playing?.progressMs ?? 0
        let sameSong = playing?.item != nil && playing?.item?.id == track?.id
        let wasPlaying = isPlaying
        // Worked out before anything changes: where the song should be by now, and how far
        // Spotify's position is from ours at the moment it was true.
        let expectedMs = interpolatedProgressMs
        let driftMs = abs(polledMs - progress(at: polledAt))
        let nextIsPlaying = playing?.isPlaying ?? false

        // Update progress and play state before assigning `track`, so observers reacting to a track
        // change already see the new song's position.
        setIfChanged(\.isPlaying, to: nextIsPlaying)
        pausedSince = playing?.item == nil || nextIsPlaying ? nil : (pausedSince ?? Date())
        quietSince = nextIsPlaying ? nil : (quietSince ?? Date())

        if let seekedAt, sameSong, Date().timeIntervalSince(seekedAt) < 3, driftMs > 1500 {
            // Spotify hasn't applied the seek yet; keep the sought position rather than snap back.
            freezeProgress(at: expectedMs)
        } else {
            seekedAt = nil
            // Polls answer after varying delays, so resetting to each one made the lyrics jitter;
            // while the song plays on where expected, keep counting from where it already is.
            let playingOnAsExpected = sameSong && wasPlaying && nextIsPlaying && driftMs <= 500
            if !playingOnAsExpected {
                // While a song plays, the same number from a new time is a new position (it started
                // over, say), so it's published even so. An episode's or ad's isn't shown, and
                // while one plays the position is counted from `lastServerProgressMs`.
                if nextIsPlaying ? playing?.item != nil : progressMs != polledMs { progressMs = polledMs }
                lastServerProgressMs = polledMs
                lastServerFetchDate = polledAt
            }
        }

        setIfChanged(\.isPlayingEpisode, to: nextIsPlaying && playing?.item == nil && playing?.type == "episode")
        setIfChanged(\.track, to: playing?.item)
        setIfChanged(\.hasAnswered, to: true)
        // Before the idle check below, which can take a while.
        polled.send()

        if playing?.item != nil {
            setIfChanged(\.statusMessage, to: nil)
        } else if let playing, playing.isPlaying, playing.type == "episode" || playing.type == "ad" {
            // Say what's playing rather than "Nothing playing"; neither has lyrics.
            setIfChanged(\.statusMessage, to: playing.type == "ad" ? "Spotify is playing an ad" : "Spotify is playing a podcast")
        } else {
            await updateIdleMessage(isCurrent: isCurrent)
        }
    }

    /// Spotify returns 204 both when nothing plays and when it hides playback,
    /// so check the account's devices (at most every 10 s) to say which.
    private func updateIdleMessage(isCurrent: () -> Bool) async {
        guard !isInBackground else {
            // Nobody sees it, so it's not worth a request; the next poll on screen says more.
            if statusMessage == nil {
                statusMessage = "Nothing playing on Spotify"
            }
            return
        }
        guard statusMessage == nil || Date().timeIntervalSince(lastIdleCheckDate) >= 10 else { return }
        lastIdleCheckDate = Date()
        #if DEBUG
        if DemoSong.isActive {
            setIfChanged(\.statusMessage, to: "Nothing playing on Spotify")
            return
        }
        #endif

        let account = accountName.map { "“\($0)”" } ?? "this account"
        let devices: [SpotifyDevice]
        do {
            devices = try await api.devices()
        } catch {
            // Stopped (logout) or interrupted by a newer command: don't restore a message over it.
            guard !error.isCancellation, !Task.isCancelled, isCurrent() else { return }
            setIfChanged(\.statusMessage, to: "Nothing playing on Spotify")
            return
        }
        guard isCurrent() else { return }
        logger.info("Idle device check: \(devices.map { "\($0.type) active=\($0.isActive) private=\($0.isPrivateSession)" }, privacy: .public)")

        if devices.isEmpty {
            setIfChanged(\.statusMessage, to: "Spotify sees no devices for \(account). Make sure Spotify on your phone is signed in to the same account and online.")
        } else if devices.contains(where: \.isPrivateSession) {
            setIfChanged(\.statusMessage, to: "Spotify Private Session is on, which hides what's playing. Turn it off in Spotify.")
        } else {
            setIfChanged(\.statusMessage, to: "Nothing playing on Spotify for \(account)")
        }
    }
}
