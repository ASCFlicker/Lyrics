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

    @Test func theAppsPlayServiceUsesThisResolver() {
        #expect(PlayService.shared.deviceResolver is ConnectDeviceResolver)
    }
}
