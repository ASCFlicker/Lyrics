import Foundation
import os

/// Asks the person which device to play on. The app's shows `DevicePicker` as a sheet; tests
/// answer straight away.
@MainActor
protocol DeviceChooser: AnyObject {
    /// Shows `store`'s devices (and, when there are none, how to open Spotify) and returns the
    /// one picked, or `nil` if the person closed it.
    func chooseDevice(from store: DeviceStore) async -> ConnectDevice?
}

/// What `PlayService` does when Spotify says no device is active: with exactly one device it
/// moves playback there; with several, or none, it asks. The play request is then retried
/// once on the chosen device.
@MainActor
final class ConnectDeviceResolver: ActiveDeviceResolver {
    static let shared = ConnectDeviceResolver(store: .shared, chooser: DevicePickerPresenter())

    private let store: DeviceStore
    private let chooser: DeviceChooser
    private var underway: Lookup?

    init(store: DeviceStore, chooser: DeviceChooser) {
        self.store = store
        self.chooser = chooser
    }

    /// One look for a device. Whoever asks while it's going on shares it, so a second play or
    /// queued song neither gives up nor puts up a second picker.
    @MainActor
    private final class Lookup {
        /// Forgotten when someone else signs in: the devices, and what was to play, aren't theirs.
        let generation: Int
        var callers: [Caller] = []
        var task: Task<String?, Never>?

        init(generation: Int) { self.generation = generation }

        var isWanted: Bool { callers.contains(where: \.isWaiting) }
        var canAsk: Bool { callers.contains { $0.canAsk && $0.isWaiting } }
    }

    @MainActor
    private final class Caller {
        let canAsk: Bool
        private let isWanted: @MainActor () -> Bool
        private let isCancelled = OSAllocatedUnfairLock(initialState: false)

        init(canAsk: Bool, isWanted: @escaping @MainActor () -> Bool) {
            self.canAsk = canAsk
            self.isWanted = isWanted
        }

        nonisolated func cancel() { isCancelled.withLock { $0 = true } }
        var isWaiting: Bool { !isCancelled.withLock { $0 } && isWanted() }
    }

    func resolveNoActiveDevice(isWanted: @escaping @MainActor () -> Bool) async -> String? {
        await resolveNoActiveDevice(canAsk: true, isWanted: isWanted)
    }

    /// `canAsk` false gives up rather than show the picker, for a play button outside the app's
    /// own window (the floating lyrics), where nobody would see it. Once `isWanted` is false for
    /// everyone waiting, as after a newer play, playback isn't moved and nobody is asked.
    func resolveNoActiveDevice(canAsk: Bool = true, isWanted: @escaping @MainActor () -> Bool = { true }) async -> String? {
        let generation = store.generation
        let caller = Caller(canAsk: canAsk, isWanted: isWanted)
        let lookup: Lookup
        if let underway, underway.generation == generation {
            lookup = underway
            lookup.callers.append(caller)
        } else {
            lookup = Lookup(generation: generation)
            lookup.callers = [caller]
            underway = lookup
            // A task of its own, so a caller that's cancelled doesn't end it for the others.
            lookup.task = Task { await findDevice(for: lookup) }
        }
        let device = await withTaskCancellationHandler { await lookup.task?.value } onCancel: { caller.cancel() }
        return generation == store.generation && caller.isWaiting ? device : nil
    }

    private func findDevice(for lookup: Lookup) async -> String? {
        defer { if underway === lookup { underway = nil } }
        let transfers = store.transferCount
        let hasDevices = await store.refreshDevices(force: true)
        guard lookup.generation == store.generation, lookup.isWanted else { return nil }
        // Moved in the device list meanwhile, so that's where to play.
        if store.transferCount != transfers { return store.transferTarget }
        guard hasDevices else { return nil }
        let candidates = store.playableDevices
        let device: ConnectDevice
        if candidates.count == 1 {
            device = candidates[0]
        } else {
            guard lookup.canAsk else { return nil }
            // One the person picks is used even if what they asked for has been overtaken.
            guard let chosen = await chooser.chooseDevice(from: store), chosen.canPlay,
                  lookup.generation == store.generation else { return nil }
            device = chosen
        }
        // Makes it the active device, so later commands without a device ID go there too. The
        // retry names the device anyway, so a failed transfer doesn't stop it.
        await store.transfer(to: device, play: false)
        // Not `device`, if it was moved again meanwhile.
        return lookup.generation == store.generation ? store.transferTarget : nil
    }
}
