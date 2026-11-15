import Foundation
import Testing
@testable import Lyrics

@Suite("Devices API")
struct DevicesAPITests {
    let spotify = StubSpotify()

    @Test func listsDevicesLeniently() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")

        let devices = try await spotify.api.connectDevices()

        // The one without a name is skipped; the rest decode, missing fields and all.
        #expect(devices.map(\.name) == ["Pocket Phone", "Living Room", "Bedroom TV", "Garage Thing"])
        let speaker = try #require(devices.first { $0.name == "Living Room" })
        #expect(speaker.deviceID == "dev-speaker")
        #expect(speaker.isActive)
        #expect(speaker.supportsVolume)
        #expect(speaker.volumePercent == 35)
        #expect(speaker.kind == .speaker)
        #expect(speaker.canPlay)

        let tv = try #require(devices.first { $0.name == "Bedroom TV" })
        #expect(tv.deviceID == nil)
        #expect(tv.isRestricted)
        #expect(!tv.canPlay)
        // Still identifiable for lists.
        #expect(tv.id != speaker.id)

        let mystery = try #require(devices.first { $0.name == "Garage Thing" })
        #expect(mystery.kind == .unknown)
        #expect(!mystery.isActive)
        #expect(!mystery.supportsVolume)
        #expect(mystery.canPlay)
    }

    @Test func noDevicesIsAnEmptyList() async throws {
        spotify.stub("GET", "me/player/devices", json: #"{"devices": []}"#)
        #expect(try await spotify.api.connectDevices().isEmpty)
    }

    @Test func transferSendsTheDeviceAndPlay() async throws {
        spotify.stub("PUT", "me/player", .noContent)

        try await spotify.api.transferPlayback(to: "dev-phone", play: true)

        let request = try #require(spotify.requests("PUT", "me/player").first)
        #expect(request.json?["device_ids"] as? [String] == ["dev-phone"])
        #expect(request.json?["play"] as? Bool == true)
        #expect(request.query.isEmpty)
    }

    @Test func transferErrorsComeThrough() async throws {
        spotify.stub("PUT", "me/player", .error(403, message: "Player command failed: Premium required", reason: "PREMIUM_REQUIRED"))

        await #expect(throws: SpotifyAPIError.premiumRequired) {
            try await spotify.api.transferPlayback(to: "dev-phone", play: false)
        }
    }

    @Test(arguments: [
        ("Computer", ConnectDevice.Kind.computer),
        ("Smartphone", .smartphone),
        ("Tablet", .tablet),
        ("Speaker", .speaker),
        ("CastAudio", .speaker),
        ("TV", .tv),
        ("CastVideo", .tv),
        ("AVR", .receiver),
        ("STB", .receiver),
        ("GameConsole", .gameConsole),
        ("AudioDongle", .cast),
        ("Automobile", .car),
        ("Smartwatch", .watch),
        ("unknown", .unknown)
    ])
    func deviceTypesMapToKinds(type: String, kind: ConnectDevice.Kind) {
        #expect(ConnectDevice.Kind(spotifyType: type) == kind)
        #expect(!kind.symbolName.isEmpty)
    }
}
