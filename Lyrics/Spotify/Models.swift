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

struct Track: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let durationMs: Int
    let artists: [Artist]
    let album: Album

    enum CodingKeys: String, CodingKey {
        case id, uri, name, artists, album
        case durationMs = "duration_ms"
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
        name = try container.decode(String.self, forKey: .name)
        durationMs = try container.decode(Int.self, forKey: .durationMs)
        artists = try container.decode([Artist].self, forKey: .artists)
        album = try container.decode(Album.self, forKey: .album)
    }
}

struct Artist: Decodable, Equatable {
    let name: String
}

struct Album: Decodable, Equatable {
    let name: String
    let images: [SpotifyImage]
}

struct SpotifyImage: Decodable, Equatable {
    let url: String?
    let width: Int?
    let height: Int?
}

struct SpotifyUser: Decodable, Equatable {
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
    let queue: [Track]

    enum CodingKeys: String, CodingKey {
        case queue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Podcast episodes have no artists or album; skip them rather than fail the whole queue.
        let items = try container.decodeIfPresent([Lenient<Track>].self, forKey: .queue) ?? []
        queue = items.compactMap(\.value)
    }
}

/// Decodes to `nil` instead of throwing, so one odd item doesn't sink an array.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
