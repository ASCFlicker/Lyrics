import Foundation

/// `GET /me/player`: what `currently-playing` reports, plus the device, the context and the
/// shuffle and repeat settings. The player polls this instead of `currently-playing`, so the
/// controls cost no extra requests.
struct PlaybackState: Decodable, Equatable {
    /// The same fields `currently-playing` has.
    let nowPlaying: CurrentlyPlaying
    let device: PlayerDevice?
    let context: PlaybackContext?
    let shuffle: Bool
    let repeatMode: RepeatMode

    enum CodingKeys: String, CodingKey {
        case device, context
        case shuffle = "shuffle_state"
        case repeatMode = "repeat_state"
    }

    init(nowPlaying: CurrentlyPlaying, device: PlayerDevice? = nil, context: PlaybackContext? = nil, shuffle: Bool = false, repeatMode: RepeatMode = .off) {
        self.nowPlaying = nowPlaying
        self.device = device
        self.context = context
        self.shuffle = shuffle
        self.repeatMode = repeatMode
    }

    init(from decoder: Decoder) throws {
        nowPlaying = try CurrentlyPlaying(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Lenient throughout: a missing or odd setting shouldn't sink the whole poll.
        device = try? container.decodeIfPresent(PlayerDevice.self, forKey: .device)
        context = try? container.decodeIfPresent(PlaybackContext.self, forKey: .context)
        shuffle = (try? container.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? false
        repeatMode = (try? container.decodeIfPresent(RepeatMode.self, forKey: .repeatMode)) ?? .off
    }

    /// The settings the controls show, apart from the song itself.
    var options: PlayerOptions {
        PlayerOptions(shuffle: shuffle, repeatMode: repeatMode, device: device, context: context)
    }
}

/// Shuffle, repeat, the device and the context, as the controls show them.
struct PlayerOptions: Equatable {
    var shuffle = false
    var repeatMode = RepeatMode.off
    var device: PlayerDevice?
    var context: PlaybackContext?

    /// The volume slider only shows for devices that let apps set it.
    var canSetVolume: Bool {
        device?.supportsVolume == true && device?.volumePercent != nil
    }

    /// The device's volume, 0 to 100.
    var volumePercent: Int? {
        get { device?.volumePercent }
        set { device?.volumePercent = newValue }
    }
}

/// Spotify's `repeat_state`.
enum RepeatMode: String, Decodable, CaseIterable {
    case off
    case context
    case track

    /// What the repeat button switches to: off, then the whole list, then this song, like Spotify.
    var next: RepeatMode {
        switch self {
        case .off: .context
        case .context: .track
        case .track: .off
        }
    }

    var symbol: String {
        self == .track ? "repeat.1" : "repeat"
    }

    var accessibilityValue: String {
        switch self {
        case .off: "Off"
        case .context: "All"
        case .track: "One song"
        }
    }
}

/// The device in `GET /me/player`, with what the volume slider needs.
struct PlayerDevice: Decodable, Equatable {
    let id: String?
    let name: String
    let type: String
    let isActive: Bool
    /// `nil` when the device doesn't report it.
    var volumePercent: Int?
    let supportsVolume: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case isActive = "is_active"
        case volumePercent = "volume_percent"
        case supportsVolume = "supports_volume"
    }

    init(id: String?, name: String, type: String, isActive: Bool = true, volumePercent: Int?, supportsVolume: Bool) {
        self.id = id
        self.name = name
        self.type = type
        self.isActive = isActive
        self.volumePercent = volumePercent
        self.supportsVolume = supportsVolume
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        isActive = (try? container.decodeIfPresent(Bool.self, forKey: .isActive)) ?? false
        volumePercent = try? container.decodeIfPresent(Int.self, forKey: .volumePercent)
        // Older answers leave it out; a reported volume means it can be set.
        supportsVolume = (try? container.decodeIfPresent(Bool.self, forKey: .supportsVolume)) ?? (volumePercent != nil)
    }
}

/// What's playing from: an album, playlist, artist or show.
struct PlaybackContext: Decodable, Equatable {
    /// `album`, `playlist`, `artist` or `show`.
    let type: String
    let uri: String

    /// Spotify can only start these at a given track (`offset.uri`); an artist context can't.
    var acceptsTrackOffset: Bool {
        type == "album" || type == "playlist" || type == "show"
    }
}
