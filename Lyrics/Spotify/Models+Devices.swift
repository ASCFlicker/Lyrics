import Foundation

/// A Spotify Connect device from `GET /me/player/devices`: a phone, computer, speaker or TV
/// running Spotify that playback can move to.
struct ConnectDevice: Decodable, Hashable, Identifiable {
    /// Spotify's ID for it. Spotify can leave it out (`null`) for devices that can't be
    /// targeted, which then can't be chosen.
    let deviceID: String?
    let name: String
    /// Spotify's type string, such as `Smartphone`, `Computer` or `Speaker`.
    let type: String
    var isActive: Bool
    let isPrivateSession: Bool
    /// Spotify won't take Web API commands for it.
    let isRestricted: Bool
    let volumePercent: Int?
    let supportsVolume: Bool

    var id: String { deviceID ?? "unnamed:\(type):\(name)" }

    /// Whether playback can be moved to it.
    var canPlay: Bool { deviceID != nil && !isRestricted }

    var kind: Kind { Kind(spotifyType: type) }

    init(
        id: String?,
        name: String,
        type: String,
        isActive: Bool = false,
        isPrivateSession: Bool = false,
        isRestricted: Bool = false,
        volumePercent: Int? = nil,
        supportsVolume: Bool = false
    ) {
        deviceID = id
        self.name = name
        self.type = type
        self.isActive = isActive
        self.isPrivateSession = isPrivateSession
        self.isRestricted = isRestricted
        self.volumePercent = volumePercent
        self.supportsVolume = supportsVolume
    }

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case isActive = "is_active"
        case isPrivateSession = "is_private_session"
        case isRestricted = "is_restricted"
        case volumePercent = "volume_percent"
        case supportsVolume = "supports_volume"
    }

    // Lenient: only the name is needed.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decodeIfPresent(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "Unknown"
        isActive = (try? container.decodeIfPresent(Bool.self, forKey: .isActive)) ?? false
        isPrivateSession = (try? container.decodeIfPresent(Bool.self, forKey: .isPrivateSession)) ?? false
        isRestricted = (try? container.decodeIfPresent(Bool.self, forKey: .isRestricted)) ?? false
        volumePercent = try? container.decodeIfPresent(Int.self, forKey: .volumePercent)
        supportsVolume = (try? container.decodeIfPresent(Bool.self, forKey: .supportsVolume)) ?? false
    }

    /// Spotify's device types, grouped by the icon they get.
    enum Kind: Equatable {
        case computer, smartphone, tablet, speaker, tv, receiver, gameConsole, cast, car, watch, unknown

        init(spotifyType: String) {
            switch spotifyType.lowercased() {
            case "computer": self = .computer
            case "smartphone": self = .smartphone
            case "tablet": self = .tablet
            case "speaker", "castaudio": self = .speaker
            case "tv", "castvideo": self = .tv
            case "avr", "stb": self = .receiver
            case "gameconsole": self = .gameConsole
            case "audiodongle": self = .cast
            case "automobile": self = .car
            case "smartwatch": self = .watch
            default: self = .unknown
            }
        }

        var symbolName: String {
            switch self {
            case .computer: "laptopcomputer"
            case .smartphone: "iphone"
            case .tablet: "ipad"
            case .speaker, .unknown: "hifispeaker"
            case .tv: "tv"
            case .receiver: "tv.and.mediabox"
            case .gameConsole: "gamecontroller"
            case .cast: "dot.radiowaves.left.and.right"
            case .car: "car"
            case .watch: "applewatch"
            }
        }
    }
}

/// `GET /me/player/devices`. A device that doesn't decode is skipped rather than failing the list.
struct ConnectDevicesResponse: Decodable {
    let devices: [ConnectDevice]

    enum CodingKeys: String, CodingKey {
        case devices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let items = try container.decodeIfPresent([Lenient<ConnectDevice>].self, forKey: .devices) ?? []
        devices = items.compactMap(\.value)
    }
}
