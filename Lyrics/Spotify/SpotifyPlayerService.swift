import Foundation
import OSLog
import UIKit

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

    private let logger = Logger(subsystem: "lyrics.app", category: "SpotifyPlayer")
    private var pollTask: Task<Void, Never>?
    private var lastServerProgressMs: Int = 0
    private var lastServerFetchDate: Date = .distantPast
    private var lastIdleCheckDate: Date = .distantPast
    /// Bumped per playback command so polls that started before it are discarded.
    private var commandGeneration = 0
    /// Spotify takes a moment to reflect commands; until then polls would undo the optimistic state.
    private var holdPollsUntil: Date = .distantPast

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
        // Logout stops polling, so forget the account here; the next sign-in may be someone else.
        accountName = nil
        statusMessage = nil
    }

    /// Wall-clock interpolated progress between polls.
    var interpolatedProgressMs: Int {
        guard isPlaying else { return progressMs }
        let elapsed = Date().timeIntervalSince(lastServerFetchDate) * 1000
        let value = lastServerProgressMs + Int(elapsed)
        if let duration = track?.durationMs {
            return min(max(0, value), duration)
        }
        return max(0, value)
    }

    // MARK: Playback control

    func togglePlayPause() {
        let shouldPlay = !isPlaying
        freezeProgress(at: interpolatedProgressMs)
        isPlaying = shouldPlay
        send { shouldPlay ? try await SpotifyAPI.shared.play() : try await SpotifyAPI.shared.pause() }
    }

    func skipToNext() {
        send { try await SpotifyAPI.shared.next() }
    }

    /// Restarts the song unless it just started, like most players.
    func skipToPrevious() {
        if interpolatedProgressMs > 3000 {
            seek(to: 0)
        } else {
            send { try await SpotifyAPI.shared.previous() }
        }
    }

    func seek(to positionMs: Int) {
        let clamped = min(max(0, positionMs), track?.durationMs ?? positionMs)
        freezeProgress(at: clamped)
        send { try await SpotifyAPI.shared.seek(to: clamped) }
    }

    private func freezeProgress(at positionMs: Int) {
        progressMs = positionMs
        lastServerProgressMs = positionMs
        lastServerFetchDate = Date()
    }

    private func send(_ command: @escaping () async throws -> Void) {
        #if DEBUG
        // The demo already applied the command locally; there's no Spotify to tell.
        if DemoSong.isActive { return }
        #endif
        commandGeneration += 1
        holdPollsUntil = .distantFuture
        commandError = nil
        Task {
            do {
                try await command()
            } catch {
                logger.error("Playback command failed: \(error.localizedDescription, privacy: .public)")
                showCommandError(error.localizedDescription)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            holdPollsUntil = .distantPast
            // Sync with Spotify's real state (also reverts the optimistic one if the command failed).
            await pollOnce()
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
    /// Plays `DemoSong` on a local clock, looping at the end, instead of polling Spotify.
    private func startDemo() {
        track = DemoSong.track
        accountName = "Demo"
        isPlaying = true
        freezeProgress(at: 0)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.interpolatedProgressMs >= DemoSong.track.durationMs {
                    self.freezeProgress(at: 0)
                }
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
            isPlaying = false
            progressMs = 0
            accountName = nil
            return
        }

        if accountName == nil, let user = try? await SpotifyAPI.shared.currentUser() {
            accountName = user.displayName ?? user.id
        }

        guard Date() >= holdPollsUntil else { return }
        let generation = commandGeneration

        do {
            let playing = try await SpotifyAPI.shared.currentlyPlaying()
            // A command went out while this request was in flight, so its answer is stale.
            guard generation == commandGeneration, Date() >= holdPollsUntil else { return }
            currentlyPlaying = playing
            track = playing?.item
            isPlaying = playing?.isPlaying ?? false
            progressMs = playing?.progressMs ?? 0
            lastServerProgressMs = progressMs
            lastServerFetchDate = Date()
            if playing?.item == nil {
                await updateIdleMessage()
            } else {
                statusMessage = nil
            }
        } catch SpotifyAPIError.unauthorized {
            do {
                _ = try await SpotifyAuthService.shared.validAccessToken()
                statusMessage = nil
            } catch {
                logger.error("Token refresh failed: \(error.localizedDescription, privacy: .public)")
                statusMessage = error.localizedDescription
            }
        } catch {
            logger.error("currently-playing failed: \(error.localizedDescription, privacy: .public)")
            statusMessage = error.localizedDescription
        }
    }

    /// Spotify returns 204 both when nothing plays and when it hides playback,
    /// so check the account's devices (at most every 10 s) to say which.
    private func updateIdleMessage() async {
        guard statusMessage == nil || Date().timeIntervalSince(lastIdleCheckDate) >= 10 else { return }
        lastIdleCheckDate = Date()

        let account = accountName.map { "“\($0)”" } ?? "this account"
        guard let devices = try? await SpotifyAPI.shared.devices() else {
            statusMessage = "Nothing playing on Spotify"
            return
        }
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
