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
    private var inFlight: Task<Void, Never>?
    /// Bumped on `reset()` so an in-flight refresh or post-transfer refresh doesn't restore an old account's devices.
    private var generation = 0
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

    /// The active device when it's another one, for "Playing on Living Room".
    var remoteActiveDevice: ConnectDevice? {
        activeDevice.flatMap { matchesThisDevice($0) ? nil : $0 }
    }

    /// Devices playback can be moved to.
    var playableDevices: [ConnectDevice] {
        devices.filter(\.canPlay)
    }

    // MARK: Loading

    /// Lists the devices again, unless that happened in the last few seconds. A refresh already
    /// on its way is joined rather than repeated.
    func refresh(force: Bool = false) async {
        if let inFlight {
            await inFlight.value
            return
        }
        guard force || Date().timeIntervalSince(lastRefresh) >= Self.minimumRefreshInterval else { return }
        let generation = self.generation
        let task = Task { await load(generation: generation) }
        inFlight = task
        await task.value
        if generation == self.generation {
            inFlight = nil
        }
    }

    /// Forgets the loaded devices, as after signing out or switching accounts.
    func reset() {
        generation += 1
        inFlight?.cancel()
        inFlight = nil
        devices = []
        hasLoaded = false
        errorMessage = nil
        transferringTo = nil
        lastRefresh = .distantPast
    }

    private func load(generation: Int) async {
        lastRefresh = Date()
        #if DEBUG
        if DemoSong.isActive {
            guard generation == self.generation else { return }
            if !hasLoaded { devices = Self.demoDevices }
            hasLoaded = true
            return
        }
        #endif
        do {
            let list = try await api.connectDevices()
            guard generation == self.generation else { return }
            set(list)
            hasLoaded = true
            errorMessage = nil
        } catch {
            guard generation == self.generation else { return }
            // The view asking went away or the session reset; neither is a failure to show.
            guard !error.isCancellation else { return }
            logger.error("Listing devices failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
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
        defer { transferringTo = nil }
        #if DEBUG
        if DemoSong.isActive {
            markActive(id)
            return true
        }
        #endif
        do {
            try await api.transferPlayback(to: id, play: play)
            errorMessage = nil
            markActive(id)
            onPlaybackChanged()
            if let refreshAfterTransfer {
                let generation = self.generation
                Task {
                    try? await Task.sleep(for: refreshAfterTransfer)
                    guard generation == self.generation else { return }
                    await refresh(force: true)
                }
            }
            return true
        } catch {
            logger.error("Transfer failed: \(error.localizedDescription, privacy: .public)")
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
