import Foundation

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
    /// The lookup going on, which a second play or queued song waits for rather than giving up
    /// or stacking pickers.
    private var underway: (task: Task<String?, Never>, number: Int, generation: Int, canAsk: Bool)?
    private var lookups = 0

    init(store: DeviceStore, chooser: DeviceChooser) {
        self.store = store
        self.chooser = chooser
    }

    func resolveNoActiveDevice() async -> String? {
        await resolveNoActiveDevice(canAsk: true)
    }

    /// `canAsk` false gives up rather than show the picker, for a play button outside the app's
    /// own window (the floating lyrics), where nobody would see it.
    func resolveNoActiveDevice(canAsk: Bool) async -> String? {
        while let underway, underway.generation == store.generation {
            let device = await underway.task.value
            // One that couldn't show the picker doesn't answer for one that can.
            if device != nil || underway.canAsk || !canAsk { return device }
        }
        lookups += 1
        let number = lookups
        // Forgotten when someone else signs in: the devices, and what was to play, aren't theirs.
        let generation = store.generation
        // A task of its own, so a caller that's cancelled doesn't end it for the others.
        let task = Task {
            let device = await findDevice(canAsk: canAsk, generation: generation)
            if underway?.number == number { underway = nil }
            return device
        }
        underway = (task, number, generation, canAsk)
        return await task.value
    }

    private func findDevice(canAsk: Bool, generation: Int) async -> String? {
        let transfers = store.transferCount
        guard await store.refreshDevices(force: true), generation == store.generation,
              transfers == store.transferCount else { return nil }
        let candidates = store.playableDevices
        let device: ConnectDevice
        if candidates.count == 1 {
            device = candidates[0]
        } else {
            guard canAsk else { return nil }
            guard let chosen = await chooser.chooseDevice(from: store), chosen.canPlay,
                  generation == store.generation, transfers == store.transferCount
            else { return nil }
            device = chosen
        }
        // Makes it the active device, so later commands without a device ID go there too. The
        // retry names the device anyway, so a failed transfer doesn't stop it.
        await store.transfer(to: device, play: false)
        guard generation == store.generation, store.transferCount == transfers + 1 else { return nil }
        return device.deviceID
    }
}
