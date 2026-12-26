import Foundation
import OSLog
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The account's Spotify Connect devices, shared by the device button, the picker and the
/// "no active device" handling. Refreshes are throttled and merged, since several device
/// buttons may ask at once and Spotify's rate limit covers the whole app.
@MainActor
final class DeviceStore: ObservableObject {
    static let shared = DeviceStore()

    /// Active device first, then in Spotify's order.
    @Published private(set) var devices: [ConnectDevice] = []
    /// Whether a list has come back at least once.
    @Published private(set) var hasLoaded = false
    /// The last failure, such as a refused transfer; cleared by the next success.
    @Published private(set) var errorMessage: String?
    /// The device a transfer is on its way to.
    @Published private(set) var transferringTo: String?

    /// A refresh sooner than this after the last one is skipped, unless forced.
    static let minimumRefreshInterval: TimeInterval = 10

    private let api: SpotifyAPI
    private let matchesThisDevice: @MainActor (ConnectDevice) -> Bool
    private let onPlaybackChanged: @MainActor () -> Void
    /// How long after a transfer to list the devices again, once Spotify has caught up.
    private let refreshAfterTransfer: Duration?
    private var lastRefresh: Date = .distantPast
    private var inFlight: (task: Task<Bool, Never>, forced: Bool)?
    /// Bumped on `reset()` so an in-flight refresh or post-transfer refresh doesn't restore an old account's devices.
    @Published private(set) var generation = 0
    /// Goes up with each transfer sent, so an earlier one ending doesn't undo a later one's state.
    private(set) var transferCount = 0
    /// Where the last one went, or is going.
    private(set) var transferTarget: String?
    /// The device the last transfer moved playback to, and how many have succeeded, so a list
    /// asked for before a transfer doesn't show the old device as active again.
    private var movedTo: String?
    private var moveCount = 0
    /// How many transfers have failed, so a list asked for before one doesn't clear its error.
    private var failedTransferCount = 0
    private let logger = Logger(subsystem: "lyrics.app", category: "Devices")

    init(
        api: SpotifyAPI = .shared,
        isThisDevice: @escaping @MainActor (ConnectDevice) -> Bool = ThisDevice.matches,
        refreshAfterTransfer: Duration? = .milliseconds(1500),
        onPlaybackChanged: @escaping @MainActor () -> Void = { SpotifyPlayerService.shared.refreshSoon() }
    ) {
        self.api = api
        matchesThisDevice = isThisDevice
        self.refreshAfterTransfer = refreshAfterTransfer
        self.onPlaybackChanged = onPlaybackChanged
    }

    var activeDevice: ConnectDevice? {
        devices.first(where: \.isActive)
    }

    func isTransferring(to device: ConnectDevice) -> Bool {
        transferringTo != nil && transferringTo == device.deviceID
    }

    /// The active device when it's another one, for "Playing on Living Room".
    var remoteActiveDevice: ConnectDevice? {
        activeDevice.flatMap { matchesThisDevice($0) ? nil : $0 }
    }

    /// Devices playback can be moved to.
    var playableDevices: [ConnectDevice] {
        devices.filter(\.canPlay)
    }

    // MARK: Loading

    func refresh(force: Bool = false) async {
        _ = await refreshDevices(force: force)
    }

    /// Automatic device selection needs a successful discovery, even when there is
    /// a cached list. A forced request replaces an older background refresh.
    func refreshDevices(force: Bool) async -> Bool {
        if let inFlight {
            if !force || inFlight.forced { return await inFlight.task.value }
            inFlight.task.cancel()
        }
        guard force || Date().timeIntervalSince(lastRefresh) >= Self.minimumRefreshInterval else { return false }
        let generation = self.generation
        let task = Task { await load(generation: generation) }
        inFlight = (task, force)
        let loaded = await task.value
        if inFlight?.task == task { inFlight = nil }
        return loaded
    }

    /// Forgets the loaded devices, as after signing out or switching accounts.
    func reset() {
        generation += 1
        inFlight?.task.cancel()
        inFlight = nil
        devices = []
        hasLoaded = false
        errorMessage = nil
        transferringTo = nil
        transferTarget = nil
        transferCount += 1
        movedTo = nil
        lastRefresh = .distantPast
    }

    private func load(generation: Int) async -> Bool {
        guard generation == self.generation, !Task.isCancelled else { return false }
        lastRefresh = Date()
        #if DEBUG
        if DemoSong.isActive {
            if !hasLoaded { devices = Self.demoDevices }
            hasLoaded = true
            return true
        }
        #endif
        let moves = moveCount
        let failures = failedTransferCount
        do {
            let list = try await api.connectDevices()
            guard generation == self.generation, !Task.isCancelled else { return false }
            if moves != moveCount, let movedTo {
                guard list.contains(where: { $0.deviceID == movedTo }) else { return false }
                set(list)
                markActive(movedTo)
            } else {
                set(list)
            }
            hasLoaded = true
            if failures == failedTransferCount { errorMessage = nil }
            return true
        } catch {
            guard generation == self.generation, moves == moveCount, failures == failedTransferCount,
                  !Task.isCancelled, !error.isCancellation else { return false }
            logger.error("Listing devices failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func set(_ list: [ConnectDevice]) {
        devices = list.filter(\.isActive) + list.filter { !$0.isActive }
    }

    // MARK: Transfer

    /// Moves playback to `device`. `play` true starts playback there; false keeps it as it
    /// is. Returns whether Spotify took it.
    @discardableResult
    func transfer(to device: ConnectDevice, play: Bool) async -> Bool {
        guard let id = device.deviceID, device.canPlay else { return false }
        transferringTo = id
        transferTarget = id
        transferCount += 1
        let transfer = transferCount
        let generation = self.generation
        defer {
            if transfer == transferCount { transferringTo = nil }
        }
        #if DEBUG
        if DemoSong.isActive {
            markActive(id)
            return true
        }
        #endif
        do {
            try await SpotifyAPI.$expectedSignIn.withValue(SpotifyAuthService.shared.currentSignIn) {
                try await api.transferPlayback(to: id, play: play)
            }
            guard generation == self.generation, transfer == transferCount else { return false }
            errorMessage = nil
            movedTo = id
            moveCount += 1
            markActive(id)
            onPlaybackChanged()
            if let refreshAfterTransfer {
                Task {
                    try? await Task.sleep(for: refreshAfterTransfer)
                    guard generation == self.generation, transfer == transferCount else { return }
                    await refresh(force: true)
                }
            }
            return true
        } catch {
            logger.error("Transfer failed: \(error.localizedDescription, privacy: .public)")
            // Nor does an earlier transfer's failure say anything about a later one.
            guard generation == self.generation, transfer == transferCount else { return false }
            failedTransferCount += 1
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Shows `id` as active straight away; the next refresh confirms it.
    private func markActive(_ id: String) {
        set(devices.map { device in
            var device = device
            device.isActive = device.deviceID == id
            return device
        })
    }

    #if DEBUG
    /// Devices for `-DemoSong`, which never asks Spotify.
    static let demoDevices = [
        ConnectDevice(id: "demo-speaker", name: "Living Room", type: "Speaker", isActive: true, volumePercent: 40, supportsVolume: true),
        ConnectDevice(id: "demo-computer", name: "Desk Computer", type: "Computer", volumePercent: 80, supportsVolume: true),
        ConnectDevice(id: "demo-phone", name: "Phone", type: "Smartphone"),
        ConnectDevice(id: "demo-tv", name: "Bedroom TV", type: "TV", isRestricted: true)
    ]
    #endif
}

/// Guesses which Connect device is the one this app runs on. The app isn't a Connect device
/// itself; Spotify running next to it is. On the Mac, Spotify uses the computer's name; on
/// iPhone and iPad the name isn't readable, so the device type decides.
enum ThisDevice {
    @MainActor
    static func matches(_ device: ConnectDevice) -> Bool {
        #if os(macOS)
        guard device.kind == .computer else { return false }
        guard let hostName else { return true }
        return device.name == hostName
        #else
        return device.kind == (UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .smartphone)
        #endif
    }

    #if os(macOS)
    /// Read once, as `Host` can be slow.
    @MainActor private static let hostName = Host.current().localizedName
    #endif
}
