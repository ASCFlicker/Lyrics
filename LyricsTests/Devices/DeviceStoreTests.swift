import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("DeviceStore")
struct DeviceStoreTests {
    let spotify = StubSpotify()
    let nudges = Counter()

    final class Counter { var count = 0 }

    func makeStore(thisDevice: String? = nil) -> DeviceStore {
        let nudges = nudges
        return DeviceStore(
            api: spotify.api,
            isThisDevice: { $0.name == thisDevice },
            refreshAfterTransfer: nil,
            onPlaybackChanged: { nudges.count += 1 }
        )
    }

    @Test func refreshPutsTheActiveDeviceFirst() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        let store = makeStore()

        await store.refresh()

        #expect(store.hasLoaded)
        #expect(store.devices.first?.name == "Living Room")
        #expect(store.activeDevice?.deviceID == "dev-speaker")
        #expect(store.devices.contains { $0.deviceID == nil })
        #expect(store.devices.allSatisfy { !store.isTransferring(to: $0) })
        // The restricted TV can't be played on.
        #expect(store.playableDevices.map(\.deviceID) == ["dev-speaker", "dev-phone", "dev-mystery"])
    }

    @Test func refreshesAreThrottledUnlessForced() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        let store = makeStore()

        await store.refresh()
        await store.refresh()
        #expect(spotify.requests("GET", "me/player/devices").count == 1)

        await store.refresh(force: true)
        #expect(spotify.requests("GET", "me/player/devices").count == 2)
    }

    @Test func simultaneousRefreshesShareOneRequest() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        let store = makeStore()

        async let first: Void = store.refresh(force: true)
        async let second: Void = store.refresh(force: true)
        _ = await (first, second)

        #expect(spotify.requests("GET", "me/player/devices").count == 1)
    }

    @Test func remoteActiveDeviceIsNilWhenPlayingHere() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")

        let elsewhere = makeStore(thisDevice: "Pocket Phone")
        await elsewhere.refresh()
        #expect(elsewhere.remoteActiveDevice?.name == "Living Room")

        let here = makeStore(thisDevice: "Living Room")
        await here.refresh()
        #expect(here.remoteActiveDevice == nil)
    }

    @Test func failedRefreshKeepsTheListAndSaysWhy() async {
        spotify.stub("GET", "me/player/devices", .fixture("devices"), .error(500, message: "Oops"))
        let store = makeStore()

        await store.refresh()
        await store.refresh(force: true)

        #expect(store.devices.count == 4)
        #expect(store.errorMessage?.contains("Oops") == true)
    }

    @Test func transferMarksTheNewDeviceActive() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .noContent)
        let store = makeStore()
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })

        let moved = await store.transfer(to: phone, play: true)

        #expect(moved)
        #expect(store.activeDevice?.deviceID == "dev-phone")
        #expect(store.devices.first?.deviceID == "dev-phone")
        #expect(store.devices.filter(\.isActive).count == 1)
        #expect(store.transferringTo == nil)
        #expect(nudges.count == 1)
        let request = try #require(spotify.requests("PUT", "me/player").first)
        #expect(request.json?["device_ids"] as? [String] == ["dev-phone"])
        #expect(request.json?["play"] as? Bool == true)
    }

    @Test func failedTransferKeepsTheOldDevice() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .error(404, message: "Device not found"))
        let store = makeStore()
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })

        let moved = await store.transfer(to: phone, play: false)

        #expect(!moved)
        #expect(store.activeDevice?.deviceID == "dev-speaker")
        #expect(store.errorMessage?.contains("Device not found") == true)
        #expect(nudges.count == 0)
    }

    @Test func restrictedDevicesAreNeverSentATransfer() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        let store = makeStore()
        await store.refresh()
        let tv = try #require(store.devices.first { $0.name == "Bedroom TV" })

        #expect(await store.transfer(to: tv, play: true) == false)
        #expect(spotify.requests("PUT", "me/player").isEmpty)
    }

    @Test func cancelledLoadLeavesNoError() async {
        spotify.stub("GET", "me/player/devices", .failure(.cancelled))
        let store = makeStore()

        await store.refresh()

        #expect(store.errorMessage == nil)
    }

    @Test func resetClearsDevicesAndDropsInFlightLoad() async {
        spotify.stub("GET", "me/player/devices", .fixture("devices"), .fixture("devices"))
        let store = makeStore()
        await store.refresh()
        #expect(!store.devices.isEmpty)

        await spotify.tokens.hold()
        let reload = Task { await store.refresh(force: true) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        store.reset()
        #expect(store.devices.isEmpty)

        await spotify.tokens.releaseAll()
        await reload.value

        #expect(store.devices.isEmpty)
    }
}
