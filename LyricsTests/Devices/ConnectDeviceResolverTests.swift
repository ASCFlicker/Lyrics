import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("ConnectDeviceResolver")
struct ConnectDeviceResolverTests {
    let spotify = StubSpotify()

    /// Answers the picker straight away and remembers what it was shown.
    final class FakeChooser: DeviceChooser {
        var answer: (([ConnectDevice]) -> ConnectDevice?)
        var shown: [[ConnectDevice]] = []

        init(answer: @escaping ([ConnectDevice]) -> ConnectDevice?) {
            self.answer = answer
        }

        func chooseDevice(from store: DeviceStore) async -> ConnectDevice? {
            shown.append(store.devices)
            return answer(store.devices)
        }
    }

    func makeStore() -> DeviceStore {
        DeviceStore(api: spotify.api, isThisDevice: { _ in false }, refreshAfterTransfer: nil, onPlaybackChanged: {})
    }

    static let oneDevice = #"{"devices": [{"id": "only", "name": "Desk", "type": "Computer", "is_active": false}]}"#
    static let noDevices = #"{"devices": []}"#

    @Test func oneDeviceIsUsedWithoutAsking() async throws {
        spotify.stub("GET", "me/player/devices", json: Self.oneDevice)
        spotify.stub("PUT", "me/player", .noContent)
        let chooser = FakeChooser { _ in Issue.record("Shouldn't ask"); return nil }
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: chooser)

        let device = await resolver.resolveNoActiveDevice()

        #expect(device == "only")
        #expect(chooser.shown.isEmpty)
        let transfer = try #require(spotify.requests("PUT", "me/player").first)
        #expect(transfer.json?["device_ids"] as? [String] == ["only"])
        #expect(transfer.json?["play"] as? Bool == false)
    }

    @Test func aFailedDiscoveryDoesntAutoSelectACachedDevice() async {
        spotify.stub("GET", "me/player/devices", .json(Self.oneDevice), .failure(.timedOut))
        let store = makeStore()
        await store.refresh()
        let resolver = ConnectDeviceResolver(store: store, chooser: FakeChooser { _ in nil })
        #expect(await resolver.resolveNoActiveDevice(canAsk: false) == nil)
        #expect(spotify.requests("PUT", "me/player").isEmpty)
    }

    @Test func severalDevicesAsk() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .noContent)
        let chooser = FakeChooser { devices in devices.first { $0.deviceID == "dev-phone" } }
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: chooser)

        let device = await resolver.resolveNoActiveDevice()

        #expect(device == "dev-phone")
        #expect(chooser.shown.count == 1)
        #expect(spotify.requests("PUT", "me/player").first?.json?["device_ids"] as? [String] == ["dev-phone"])
    }

    @Test func cancellingGivesUp() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })

        #expect(await resolver.resolveNoActiveDevice() == nil)
        #expect(spotify.requests("PUT", "me/player").isEmpty)
    }

    @Test func noDevicesShowsThePickerToOpenSpotify() async {
        spotify.stub("GET", "me/player/devices", json: Self.noDevices)
        let chooser = FakeChooser { _ in nil }
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: chooser)

        #expect(await resolver.resolveNoActiveDevice() == nil)
        // The picker's empty state carries the Open Spotify button.
        #expect(chooser.shown == [[]])
    }

    @Test func onlyRestrictedDevicesStillAsk() async {
        spotify.stub("GET", "me/player/devices", json: #"{"devices": [{"id": null, "name": "TV", "type": "TV", "is_restricted": true}]}"#)
        let chooser = FakeChooser { $0.first }
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: chooser)

        // Picking a device that can't be controlled doesn't count.
        #expect(await resolver.resolveNoActiveDevice() == nil)
        #expect(chooser.shown.count == 1)
    }

    @Test func aFailedTransferStillRetriesOnTheDevice() async {
        spotify.stub("GET", "me/player/devices", json: Self.oneDevice)
        spotify.stub("PUT", "me/player", .error(502, message: "Bad gateway"))
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })

        #expect(await resolver.resolveNoActiveDevice() == "only")
    }

    @Test func playServiceRetriesOnTheResolvedDevice() async throws {
        spotify.stub("GET", "me/player/devices", json: Self.oneDevice)
        spotify.stub("PUT", "me/player", .noContent)
        spotify.stub("PUT", "me/player/play", .error(404, message: "Player command failed: No active device found", reason: "NO_ACTIVE_DEVICE"), .noContent)
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })
        let service = PlayService(api: spotify.api, deviceResolver: resolver) {}

        await service.play(contextURI: "spotify:album:al1")

        #expect(service.errorMessage == nil)
        let plays = spotify.requests("PUT", "me/player/play")
        #expect(plays.count == 2)
        #expect(plays[0].query["device_id"] == nil)
        #expect(plays[1].query["device_id"] == "only")
        #expect(plays[1].json?["context_uri"] as? String == "spotify:album:al1")
        // Transfer happened between the two plays.
        let paths = spotify.requests.map { "\($0.method) \($0.path)" }
        #expect(paths == ["PUT me/player/play", "GET me/player/devices", "PUT me/player", "PUT me/player/play"])
    }

    @Test func playServiceSaysOpenSpotifyWhenNothingIsChosen() async {
        spotify.stub("GET", "me/player/devices", json: Self.noDevices)
        spotify.stub("PUT", "me/player/play", .error(404, message: "No active device found", reason: "NO_ACTIVE_DEVICE"))
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })
        let service = PlayService(api: spotify.api, deviceResolver: resolver) {}

        await service.play(contextURI: "spotify:album:al1")

        #expect(service.errorMessage == SpotifyAPIError.noActiveDevice.errorDescription)
        #expect(spotify.requests("PUT", "me/player/play").count == 1)
    }

    // MARK: Two at once

    /// Leaves the picker up until the test answers it.
    final class WaitingChooser: DeviceChooser {
        private(set) var shown = 0
        private var waiting: [CheckedContinuation<ConnectDevice?, Never>] = []

        func chooseDevice(from store: DeviceStore) async -> ConnectDevice? {
            shown += 1
            return await withCheckedContinuation { waiting.append($0) }
        }

        func pick(_ device: ConnectDevice?) {
            let answered = waiting
            waiting = []
            answered.forEach { $0.resume(returning: device) }
        }
    }

    /// Spotify plays and queues only on a named device.
    func stubNothingActive(devices: String) {
        spotify.stub("GET", "me/player/devices", json: devices)
        spotify.stub("PUT", "me/player", .noContent)
        for (method, path) in [("PUT", "me/player/play"), ("POST", "me/player/queue")] {
            spotify.stub(method, path) { request in
                request.query["device_id"] == nil ? .error(404, message: "No active device found", reason: "NO_ACTIVE_DEVICE") : .noContent
            }
        }
    }

    @Test func aSecondPlayWhileTheDeviceIsLookedForStillPlays() async {
        stubNothingActive(devices: Self.oneDevice)
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })
        let service = PlayService(api: spotify.api, deviceResolver: resolver) {}
        // The first play is refused, and its look at the devices waits.
        await spotify.tokens.hold(after: 1)
        let first = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        let second = Task { await service.play(contextURI: "spotify:album:al2") }
        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 2 })
        try? await Task.sleep(for: .milliseconds(100))
        await spotify.tokens.releaseAll()
        _ = await first.value

        #expect(await second.value)
        #expect(service.errorMessage == nil)
        let played = spotify.requests("PUT", "me/player/play").filter { $0.query["device_id"] != nil }
        #expect(played.map { $0.json?["context_uri"] as? String } == ["spotify:album:al2"])
    }

    @Test func aSecondPlayBehindThePickerGoesToTheDevicePicked() async throws {
        stubNothingActive(devices: #"{"devices": [{"id": "a", "name": "A", "type": "Computer"}, {"id": "b", "name": "B", "type": "Speaker"}]}"#)
        let store = makeStore()
        let chooser = WaitingChooser()
        let service = PlayService(api: spotify.api, deviceResolver: ConnectDeviceResolver(store: store, chooser: chooser)) {}
        let first = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { chooser.shown == 1 })
        let second = Task { await service.play(contextURI: "spotify:album:al2") }
        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 2 })
        // Time for the second to give up, if it's going to.
        try await Task.sleep(for: .milliseconds(100))
        chooser.pick(store.playableDevices.last)
        _ = await first.value

        #expect(await second.value)
        #expect(chooser.shown == 1)
        #expect(service.errorMessage == nil)
        let played = spotify.requests("PUT", "me/player/play").filter { $0.query["device_id"] != nil }
        #expect(played.map { $0.json?["context_uri"] as? String } == ["spotify:album:al2"])
        #expect(played.map { $0.query["device_id"] } == ["b"])
    }

    @Test func twoSongsQueuedWithNothingActiveBothGo() async {
        stubNothingActive(devices: Self.oneDevice)
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })
        let service = PlayService(api: spotify.api, deviceResolver: resolver) {}
        await spotify.tokens.hold()
        let first = Task { await service.addToQueue(uri: "spotify:episode:e1") }
        let second = Task { await service.addToQueue(uri: "spotify:episode:e2") }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()

        #expect(await first.value)
        #expect(await second.value)
        #expect(service.errorMessage == nil)
        let queued = spotify.requests("POST", "me/player/queue").filter { $0.query["device_id"] == "only" }
        #expect(Set(queued.compactMap { $0.query["uri"] }) == ["spotify:episode:e1", "spotify:episode:e2"])
    }

    /// The floating lyrics can't show the picker, but a play in the app right after can.
    @Test func aLookupThatCouldntAskDoesntStopOneThatCan() async {
        stubNothingActive(devices: Self.noDevices)
        let chooser = FakeChooser { _ in nil }
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: chooser)
        await spotify.tokens.hold()
        let quiet = Task { await resolver.resolveNoActiveDevice(canAsk: false) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let asking = Task { await resolver.resolveNoActiveDevice(canAsk: true) }
        try? await Task.sleep(for: .milliseconds(50))
        await spotify.tokens.releaseAll()

        #expect(await quiet.value == nil)
        #expect(await asking.value == nil)
        #expect(chooser.shown.count == 1)
        // Neither lookup is left behind for the next.
        #expect(await resolver.resolveNoActiveDevice() == nil)
        #expect(chooser.shown.count == 2)
    }

    // MARK: Overtaken

    var transfers: [[String]] {
        spotify.requests("PUT", "me/player").compactMap { $0.json?["device_ids"] as? [String] }
    }

    @Test func aLookupForAnEarlierAccountDoesntMoveTheNextOnesPlayback() async {
        spotify.stub("GET", "me/player/devices", json: Self.oneDevice)
        spotify.stub("PUT", "me/player", .noContent)
        let store = makeStore()
        let resolver = ConnectDeviceResolver(store: store, chooser: FakeChooser { _ in nil })
        await spotify.tokens.hold()
        let quiet = Task { await resolver.resolveNoActiveDevice(canAsk: false) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        // Runs once the caller below has joined the quiet lookup.
        let signIn = Task { @MainActor in
            store.reset()
            await spotify.tokens.switchAccount()
            await spotify.tokens.releaseAll()
        }

        #expect(await resolver.resolveNoActiveDevice(canAsk: true) == nil)
        await signIn.value
        #expect(await quiet.value == nil)
        #expect(transfers.isEmpty)
    }

    /// The first play looks for a device while a newer one plays without needing to.
    @Test(arguments: [Self.oneDevice, #"{"devices": [{"id": "a", "name": "A", "type": "Computer"}, {"id": "b", "name": "B", "type": "Speaker", "is_active": true}]}"#])
    func anOvertakenPlayNeitherMovesPlaybackNorAsks(devices: String) async {
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"), .noContent)
        spotify.stub("GET", "me/player/devices", json: devices)
        spotify.stub("PUT", "me/player", .noContent)
        let chooser = FakeChooser { _ in nil }
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: chooser)
        let service = PlayService(api: spotify.api, deviceResolver: resolver, onPlaybackChanged: {}, currentSignIn: { 0 })
        await spotify.tokens.hold(after: 1)
        let first = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        #expect(await service.play(contextURI: "spotify:album:al2"))
        await spotify.tokens.releaseAll()

        #expect(await first.value == false)
        #expect(chooser.shown.isEmpty)
        #expect(transfers.isEmpty)
        #expect(service.errorMessage == nil)
    }

    @Test func aCancelledPlayDoesntMovePlayback() async {
        stubNothingActive(devices: Self.oneDevice)
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })
        let service = PlayService(api: spotify.api, deviceResolver: resolver, onPlaybackChanged: {}, currentSignIn: { 0 })
        await spotify.tokens.hold(after: 1)
        let play = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        play.cancel()
        await spotify.tokens.releaseAll()

        #expect(await play.value == false)
        #expect(transfers.isEmpty)
    }

    /// One of two that share a lookup is cancelled; the other still gets its device.
    @Test func cancellingOneOfTwoLeavesTheOther() async {
        spotify.stub("GET", "me/player/devices", json: Self.oneDevice)
        spotify.stub("PUT", "me/player", .noContent)
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: FakeChooser { _ in nil })
        await spotify.tokens.hold()
        let first = Task { await resolver.resolveNoActiveDevice() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let second = Task { await resolver.resolveNoActiveDevice() }
        try? await Task.sleep(for: .milliseconds(50))
        first.cancel()
        await spotify.tokens.releaseAll()

        #expect(await first.value == nil)
        #expect(await second.value == "only")
        #expect(transfers == [["only"]])
    }

    /// Picked by the person, so it's where playback goes, whatever they'd asked to play first.
    @Test func aDevicePickedForAnOvertakenPlayIsStillUsed() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .noContent)
        let store = makeStore()
        let chooser = WaitingChooser()
        let resolver = ConnectDeviceResolver(store: store, chooser: chooser)
        var isWanted = true
        let play = Task { await resolver.resolveNoActiveDevice(isWanted: { isWanted }) }
        #expect(await waitUntil { chooser.shown == 1 })
        isWanted = false
        chooser.pick(store.devices.first { $0.deviceID == "dev-phone" })

        // Not for the play that was overtaken, though.
        #expect(await play.value == nil)
        #expect(transfers == [["dev-phone"]])
    }

    /// Someone picks a device in the device list while the app is still looking for one.
    @Test func aDeviceMovedToMeanwhileIsWhereItPlays() async throws {
        stubNothingActive(devices: Self.oneDevice)
        let store = makeStore()
        await store.refresh()
        let device = try #require(store.devices.first)
        let resolver = ConnectDeviceResolver(store: store, chooser: FakeChooser { _ in nil })
        let service = PlayService(api: spotify.api, deviceResolver: resolver, onPlaybackChanged: {}, currentSignIn: { 0 })
        await spotify.tokens.hold(after: 1)
        let play = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        #expect(await store.transfer(to: device, play: false))
        await spotify.tokens.releaseAll()

        #expect(await play.value)
        #expect(service.errorMessage == nil)
        #expect(spotify.requests("PUT", "me/player/play").last?.query["device_id"] == "only")
        // The one made by hand.
        #expect(transfers == [["only"]])
    }

    @Test func theAppsPlayServiceUsesThisResolver() {
        #expect(PlayService.shared.deviceResolver is ConnectDeviceResolver)
    }
}
