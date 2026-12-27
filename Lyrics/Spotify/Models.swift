import Foundation

struct CurrentlyPlaying: Decodable, Equatable {
    let isPlaying: Bool
    let progressMs: Int?
    let item: Track?
    let timestamp: Int64?
    /// `track`, `episode`, `ad`, or `unknown`. Episodes and ads come without an `item`.
    var type: String? = nil

    enum CodingKeys: String, CodingKey {
        case isPlaying = "is_playing"
        case progressMs = "progress_ms"
        case item
        case timestamp
        case type = "currently_playing_type"
    }
}

extension CurrentlyPlaying {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isPlaying = try container.decode(Bool.self, forKey: .isPlaying)
        progressMs = try container.decodeIfPresent(Int.self, forKey: .progressMs)
        // An item that doesn't decode counts as no item; failing the whole poll would leave
        // the previous song on screen, still "playing".
        item = try? container.decodeIfPresent(Track.self, forKey: .item)
        timestamp = try container.decodeIfPresent(Int64.self, forKey: .timestamp)
        type = try container.decodeIfPresent(String.self, forKey: .type)
    }
}

struct Track: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let durationMs: Int
    let artists: [Artist]
    /// Empty (no name, images or id) for an album's own track listing, which leaves it out.
    let album: Album
    /// `spotify:track:…`, or `spotify:local:…` for local files.
    var uri: String? = nil
    var trackNumber: Int? = nil
    var discNumber: Int? = nil
    var explicit = false

    enum CodingKeys: String, CodingKey {
        case id, uri, name, artists, album, explicit
        case durationMs = "duration_ms"
        case trackNumber = "track_number"
        case discNumber = "disc_number"
    }

    /// What to hand Spotify to play or queue this track.
    var playURI: String {
        uri ?? "spotify:track:\(id)"
    }

    /// Its page on the web, which opens the Spotify app where that is; none for local files.
    var webURL: URL? {
        let parts = playURI.split(separator: ":")
        guard parts.count == 3, parts[1] == "track" || parts[1] == "episode" else { return nil }
        return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
    }

    var artistNames: String {
        artists.map(\.name).joined(separator: ", ")
    }

    var durationSeconds: Int {
        Int((Double(durationMs) / 1000.0).rounded())
    }

    var artworkURL: URL? {
        album.images.sorted { $0.width ?? 0 > $1.width ?? 0 }.first?.url.flatMap(URL.init(string:))
    }
}

extension Track {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Local files have no id; their uri (`spotify:local:…`) still tells songs apart.
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? container.decode(String.self, forKey: .uri)
        // Spotify may not know a local file's title, length or artist, but can still play it.
        name = container.lenient(String.self, .name) ?? ""
        durationMs = container.lenient(Int.self, .durationMs) ?? 0
        // Still required: podcast episodes in the queue have none, and are left out by that.
        artists = try container.decode([Artist].self, forKey: .artists)
        album = try container.decodeIfPresent(Album.self, forKey: .album) ?? Album(name: "", images: [])
        uri = try? container.decodeIfPresent(String.self, forKey: .uri)
        trackNumber = try? container.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try? container.decodeIfPresent(Int.self, forKey: .discNumber)
        explicit = (try? container.decodeIfPresent(Bool.self, forKey: .explicit)) ?? false
    }
}

struct Artist: Decodable, Hashable {
    let name: String
    var id: String? = nil
    var uri: String? = nil

    enum CodingKeys: String, CodingKey {
        case name, id, uri
    }
}

extension Artist {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.lenient(String.self, .name) ?? ""
        id = try container.decodeIfPresent(String.self, forKey: .id)
        uri = try container.decodeIfPresent(String.self, forKey: .uri)
    }
}

struct Album: Decodable, Hashable {
    let name: String
    let images: [SpotifyImage]
    var id: String? = nil
    var uri: String? = nil

    enum CodingKeys: String, CodingKey {
        case name, images, id, uri
    }
}

extension Album {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.lenient(String.self, .name) ?? ""
        images = try container.decode([SpotifyImage].self, forKey: .images)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        uri = try container.decodeIfPresent(String.self, forKey: .uri)
    }
}

struct SpotifyImage: Decodable, Hashable {
    let url: String?
    let width: Int?
    let height: Int?
}

struct SpotifyUser: Decodable, Hashable {
    let id: String
    let displayName: String?

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
    }
}

struct DevicesResponse: Decodable {
    let devices: [SpotifyDevice]
}

struct SpotifyDevice: Decodable, Equatable {
    let name: String
    let type: String
    let isActive: Bool
    let isPrivateSession: Bool

    enum CodingKeys: String, CodingKey {
        case name, type
        case isActive = "is_active"
        case isPrivateSession = "is_private_session"
    }
}

struct QueueResponse: Decodable {
    /// The songs.
    let queue: [Track]
    /// Something `queue` leaves out, such as a podcast episode, plays before them.
    let startsWithOther: Bool

    init(queue: [Track] = [], startsWithOther: Bool = false) {
        self.queue = queue
        self.startsWithOther = startsWithOther
    }

    enum CodingKeys: String, CodingKey {
        case queue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Podcast episodes have no artists or album; skip them rather than fail the whole queue.
        let items = try container.decodeIfPresent([Lenient<Track>].self, forKey: .queue) ?? []
        queue = items.compactMap(\.value)
        startsWithOther = items.first.map { $0.value == nil } ?? false
    }
}

/// Decodes to `nil` instead of throwing, so one odd item doesn't sink an array.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
