import Foundation
import OSLog
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class SpotifyPlayerService: ObservableObject {
    static let shared = SpotifyPlayerService()

    @Published private(set) var currentlyPlaying: CurrentlyPlaying?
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
    /// When Spotify first reported the current song paused; `nil` while it plays.
    private var pausedSince: Date?
    /// The sign-in `accountName` was last fetched for; a new sign-in may be another account.
    private var accountSignIn: Int?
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
    private var isInBackground = false
    /// Set while something shows the lyrics off screen (the iPhone's Picture in Picture window),
    /// which keeps the app running: polling then carries on in the background, so the lyrics
    /// stay in step with Spotify.
    var keepsPollingInBackground = false {
        didSet { updateLiveness() }
    }
    /// Set while the app holds songs in its Up Next list (`UpNext`) and a song is loaded, to
    /// hand the next to Spotify before that song ends. A Mac app keeps running with its window
    /// out of sight, so it keeps polling then; iOS suspends an app off screen anyway, and
    /// `UpNext` hands the next song over as the app leaves instead.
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

    private init() {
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
            }
        ]
        #else
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appDidEnterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appWillEnterForeground() }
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
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        // Logout stops polling, so forget the account and its song here; the next sign-in may be
        // someone else, who would otherwise see a recently paused song for the rest of its hold.
        commandGeneration += 1
        accountName = nil
        accountSignIn = nil
        statusMessage = nil
        commandError = nil
        currentlyPlaying = nil
        track = nil
        options = nil
        isPlaying = false
        pausedSince = nil
        seekedAt = nil
        backgroundedAt = nil
        freezeProgress(at: 0)
    }

    /// Wall-clock interpolated progress between polls.
    var interpolatedProgressMs: Int {
        progress(at: Date(), durationMs: track?.durationMs)
    }

    /// Interpolated progress clamped to `durationMs`, used when switching to a new track before `track` finishes assigning.
    func progressMs(clampedTo durationMs: Int?) -> Int {
        progress(at: Date(), durationMs: durationMs)
    }

    /// The position in milliseconds at `date`, counted on from the last known one while playing.
    private func progress(at date: Date, durationMs: Int? = nil) -> Int {
        guard isPlaying else { return progressMs }
        var date = date
        if let backgroundedAt {
            // The song may have been paused, skipped or sought while the app was suspended, and
            // counting on across that gap raced the lyrics to the song's end and back. Until a
            // fresh poll, stop at the last moment the position was known.
            date = min(date, max(backgroundedAt, lastServerFetchDate))
        }
        let value = lastServerProgressMs + Int(date.timeIntervalSince(lastServerFetchDate) * 1000)
        if let duration = durationMs ?? track?.durationMs {
            return min(max(0, value), duration)
        }
        return max(0, value)
    }

    // MARK: App lifecycle

    private func appDidEnterBackground() {
        isInBackground = true
        updateLiveness()
    }

    private func appWillEnterForeground() {
        isInBackground = false
        updateLiveness()
    }

    /// Polls while the app is on screen, or off screen while something keeps it running.
    private func updateLiveness() {
        let isLive = Self.isLive(
            inBackground: isInBackground,
            keepsPollingInBackground: keepsPollingInBackground,
            holdsUpNext: keepsPollingForUpNext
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
    /// while Up Next holds songs to hand over.
    nonisolated static func isLive(
        inBackground: Bool,
        keepsPollingInBackground: Bool,
        holdsUpNext: Bool,
        isMac: Bool = isMacApp
    ) -> Bool {
        !inBackground || keepsPollingInBackground || (isMac && holdsUpNext)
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

    func togglePlayPause() {
        let shouldPlay = !isPlaying
        freezeProgress(at: interpolatedProgressMs)
        isPlaying = shouldPlay
        send { shouldPlay ? try await SpotifyAPI.shared.play() : try await SpotifyAPI.shared.pause() }
    }

    func skipToNext() {
        // A skip replaces any seek Spotify hasn't applied yet.
        seekedAt = nil
        let upNext = UpNext.shared
        #if DEBUG
        if DemoSong.isActive {
            // The demo can't skip, but the song the skip would play leaves Up Next.
            Task { await upNext.handOffBeforeSkipping() }
        }
        #endif
        send {
            // A song queued in the app hasn't gone to Spotify yet; give it over first, so the
            // skip lands on it, and give Spotify a moment, as it doesn't promise to apply a
            // queue request before a skip sent after it.
            if await upNext.handOffBeforeSkipping() {
                try? await Task.sleep(for: .milliseconds(300))
            }
            try await SpotifyAPI.shared.next()
        }
    }

    /// Restarts the song unless it just started, like most players.
    func skipToPrevious() {
        if interpolatedProgressMs > 3000 {
            seek(to: 0)
        } else {
            seekedAt = nil
            send { try await SpotifyAPI.shared.previous() }
        }
    }

    func seek(to positionMs: Int) {
        let clamped = min(max(0, positionMs), track?.durationMs ?? positionMs)
        freezeProgress(at: clamped)
        seekedAt = Date()
        send { try await SpotifyAPI.shared.seek(to: clamped) }
    }

    func setShuffle(_ isOn: Bool) {
        guard var options else { return }
        options.shuffle = isOn
        self.options = options
        send { try await SpotifyAPI.shared.setShuffle(isOn) }
    }

    /// Off, then the whole album or playlist, then this song, then off again.
    func cycleRepeat() {
        guard var options else { return }
        let mode = options.repeatMode.next
        options.repeatMode = mode
        self.options = options
        send { try await SpotifyAPI.shared.setRepeat(mode) }
    }

    /// Sets the device's volume, 0 to 100. Callers throttle drags.
    func setVolume(_ percent: Int) {
        guard var options, options.canSetVolume else { return }
        let percent = min(100, max(0, percent))
        options.device?.volumePercent = percent
        self.options = options
        send { try await SpotifyAPI.shared.setVolume(percent) }
    }

    /// Playback was changed outside these controls (`PlayService` started an album, say), so
    /// polls already in flight are stale; polls again once Spotify has had a moment to apply it.
    func refreshSoon() {
        #if DEBUG
        if DemoSong.isActive { return }
        #endif
        guard pollTask != nil else { return }
        seekedAt = nil
        send {}
    }

    private func freezeProgress(at positionMs: Int) {
        progressMs = positionMs
        lastServerProgressMs = positionMs
        lastServerFetchDate = Date()
        // The position is known as of now (a seek or play right after coming back, say), so it
        // counts on from here rather than waiting for a poll.
        backgroundedAt = nil
    }

    private func send(_ command: @escaping () async throws -> Void) {
        #if DEBUG
        // The demo already applied the command locally; there's no Spotify to tell.
        if DemoSong.isActive { return }
        #endif
        commandGeneration += 1
        pendingCommands += 1
        commandError = nil
        Task {
            do {
                try await command()
            } catch {
                logger.error("Playback command failed: \(error.localizedDescription, privacy: .public)")
                showCommandError(error.localizedDescription)
                // A seek that failed won't be applied, so the poll below should put Spotify's
                // position back rather than wait for it.
                seekedAt = nil
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            pendingCommands -= 1
            // Once every command is in, sync with Spotify's real state (also reverts the
            // optimistic one if a command failed).
            if pendingCommands == 0 {
                await pollOnce()
            }
        }
    }

    private func showCommandError(_ message: String) {
        commandError = message
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if commandError == message {
                commandError = nil
            }
        }
    }

    #if DEBUG
    /// Plays `DemoSong` on a local clock, looping at the end, instead of polling Spotify. Each
    /// second it reports the song the way a poll would, and like Spotify it stops reporting the
    /// song once it has been paused for a while. Once the app's hold has ended and "Nothing
    /// playing" has shown for a while, the song starts again from the beginning.
    private func startDemo() {
        accountName = "Demo"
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

    private func pollOnce() async {
        guard SpotifyAuthService.shared.isAuthenticated else {
            currentlyPlaying = nil
            track = nil
            options = nil
            isPlaying = false
            progressMs = 0
            accountName = nil
            return
        }
        // iOS soon suspends the app off screen; the poll when it comes back catches up.
        guard let shownSince = onScreenSince else { return }

        // Fetched again after every sign-in, and at most every 30 s while it fails (e.g. the 403
        // for accounts missing from the app's user list), so it doesn't double the request rate.
        let signIn = SpotifyAuthService.shared.signInGeneration
        if accountSignIn != signIn || (accountName == nil && Date().timeIntervalSince(lastAccountFetchDate) >= 30) {
            accountSignIn = signIn
            lastAccountFetchDate = Date()
            let user = try? await SpotifyAPI.shared.currentUser()
            // A logout or another sign-in while this was in flight makes the answer stale.
            if signIn == SpotifyAuthService.shared.signInGeneration, SpotifyAuthService.shared.isAuthenticated {
                accountName = user.map { $0.displayName ?? $0.id }
            }
        }

        guard pendingCommands == 0 else { return }
        let generation = commandGeneration
        let sentAt = Date()

        do {
            // `/me/player` answers what `currently-playing` does plus shuffle, repeat and the
            // device, so the controls cost no extra requests.
            let state = try await SpotifyAPI.shared.playbackState()
            let receivedAt = Date()
            let isCurrent: () -> Bool = { [weak self] in
                guard let self else { return false }
                return generation == self.commandGeneration
                    && self.pendingCommands == 0
                    && self.onScreenSince == shownSince
                    && SpotifyAuthService.shared.isAuthenticated
            }
            // A command (or logout) happened while this request was in flight, so its answer is
            // stale. So is one to a request sent before the app last came on screen, which may
            // have waited out a suspension.
            guard isCurrent() else { return }
            backgroundedAt = nil
            // The position was true somewhere between sending and receiving; the middle is the best guess.
            await apply(
                state?.nowPlaying,
                polledAt: sentAt.addingTimeInterval(receivedAt.timeIntervalSince(sentAt) / 2),
                isCurrent: isCurrent
            )
            guard isCurrent() else { return }
            options = Self.options(from: state, keeping: options, showingSong: track != nil)
        } catch SpotifyAPIError.unauthorized {
            guard generation == commandGeneration else { return }
            do {
                _ = try await SpotifyAuthService.shared.validAccessToken()
                guard generation == commandGeneration else { return }
                statusMessage = nil
            } catch {
                logger.error("Token refresh failed: \(error.localizedDescription, privacy: .public)")
                // A refresh Spotify refused signs out, which stops this and clears the status; it
                // shouldn't come back to greet the next sign-in.
                guard generation == commandGeneration else { return }
                statusMessage = error.localizedDescription
            }
        } catch {
            // Includes the cancellation from a logout, which shouldn't greet the next sign-in, and
            // requests cut off by a suspension.
            guard generation == commandGeneration, onScreenSince == shownSince else { return }
            logger.error("Player state failed: \(error.localizedDescription, privacy: .public)")
            statusMessage = error.localizedDescription
        }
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
            isPlaying = false
            freezeProgress(at: lastServerProgressMs)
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
        isPlaying = nextIsPlaying
        pausedSince = playing?.item == nil || nextIsPlaying ? nil : (pausedSince ?? Date())

        if let seekedAt, sameSong, Date().timeIntervalSince(seekedAt) < 3, driftMs > 1500 {
            // Spotify hasn't applied the seek yet; keep the sought position rather than snap back.
            freezeProgress(at: expectedMs)
        } else {
            seekedAt = nil
            // Polls answer after varying delays, so resetting to each one made the lyrics jitter;
            // while the song plays on where expected, keep counting from where it already is.
            let playingOnAsExpected = sameSong && wasPlaying && nextIsPlaying && driftMs <= 500
            if !playingOnAsExpected {
                progressMs = polledMs
                lastServerProgressMs = polledMs
                lastServerFetchDate = polledAt
            }
        }

        currentlyPlaying = playing
        track = playing?.item

        if playing?.item != nil {
            statusMessage = nil
        } else if let playing, playing.isPlaying, playing.type == "episode" || playing.type == "ad" {
            // Say what's playing rather than "Nothing playing"; neither has lyrics.
            statusMessage = playing.type == "ad" ? "Spotify is playing an ad" : "Spotify is playing a podcast"
        } else {
            await updateIdleMessage(isCurrent: isCurrent)
        }
    }

    /// Spotify returns 204 both when nothing plays and when it hides playback,
    /// so check the account's devices (at most every 10 s) to say which.
    private func updateIdleMessage(isCurrent: () -> Bool) async {
        guard statusMessage == nil || Date().timeIntervalSince(lastIdleCheckDate) >= 10 else { return }
        lastIdleCheckDate = Date()
        #if DEBUG
        if DemoSong.isActive {
            statusMessage = "Nothing playing on Spotify"
            return
        }
        #endif

        let account = accountName.map { "“\($0)”" } ?? "this account"
        let devices: [SpotifyDevice]
        do {
            devices = try await SpotifyAPI.shared.devices()
        } catch {
            // Stopped (logout) or interrupted by a newer command: don't restore a message over it.
            guard !error.isCancellation, !Task.isCancelled, isCurrent() else { return }
            statusMessage = "Nothing playing on Spotify"
            return
        }
        guard isCurrent() else { return }
        logger.info("Idle device check: \(devices.map { "\($0.type) active=\($0.isActive) private=\($0.isPrivateSession)" }, privacy: .public)")

        if devices.isEmpty {
            statusMessage = "Spotify sees no devices for \(account). Make sure Spotify on your phone is signed in to the same account and online."
        } else if devices.contains(where: \.isPrivateSession) {
            statusMessage = "Spotify Private Session is on, which hides what's playing. Turn it off in Spotify."
        } else {
            statusMessage = "Nothing playing on Spotify for \(account)"
        }
    }
}
