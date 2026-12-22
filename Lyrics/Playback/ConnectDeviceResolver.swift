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
    private var isChoosing = false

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
        await store.refresh(force: true)
        let candidates = store.playableDevices
        let device: ConnectDevice
        if candidates.count == 1 {
            device = candidates[0]
        } else {
            guard canAsk else { return nil }
            // A second play while the picker is up gives up rather than stacking pickers.
            guard !isChoosing else { return nil }
            isChoosing = true
            defer { isChoosing = false }
            guard let chosen = await chooser.chooseDevice(from: store), chosen.canPlay else { return nil }
            device = chosen
        }
        // Makes it the active device, so later commands without a device ID go there too. The
        // retry names the device anyway, so a failed transfer doesn't stop it.
        await store.transfer(to: device, play: false)
        return device.deviceID
    }
}
