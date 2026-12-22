import Foundation

/// The body of `POST /me/playlists` and `PUT /playlists/{id}`. Fields left `nil` aren't sent,
/// so Spotify leaves them as they are.
struct PlaylistDetailsChange: Encodable, Equatable {
    var name: String?
    var description: String?
    var isPublic: Bool?

    enum CodingKeys: String, CodingKey {
        case name, description
        case isPublic = "public"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(isPublic, forKey: .isPublic)
    }
}

struct PlaylistAddRequest: Encodable {
    var uris: [String]
    var position: Int?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(uris, forKey: .uris)
        try container.encodeIfPresent(position, forKey: .position)
    }

    enum CodingKeys: String, CodingKey { case uris, position }
}

struct PlaylistRemoveRequest: Encodable {
    struct Item: Encodable { var uri: String }

    var items: [Item]
    var snapshotID: String?

    enum CodingKeys: String, CodingKey {
        case items
        case snapshotID = "snapshot_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encodeIfPresent(snapshotID, forKey: .snapshotID)
    }
}

struct PlaylistReorderRequest: Encodable {
    var rangeStart: Int
    var insertBefore: Int
    var rangeLength: Int
    var snapshotID: String?

    enum CodingKeys: String, CodingKey {
        case rangeStart = "range_start"
        case insertBefore = "insert_before"
        case rangeLength = "range_length"
        case snapshotID = "snapshot_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rangeStart, forKey: .rangeStart)
        try container.encode(insertBefore, forKey: .insertBefore)
        try container.encode(rangeLength, forKey: .rangeLength)
        try container.encodeIfPresent(snapshotID, forKey: .snapshotID)
    }
}

/// What Spotify answers to a change of a playlist's songs.
struct PlaylistSnapshot: Decodable {
    var snapshotID: String?

    enum CodingKeys: String, CodingKey {
        case snapshotID = "snapshot_id"
    }
}

extension SimplifiedPlaylist {
    /// Whether the user may rename it or change its description or visibility: only the owner.
    func isOwned(byUserID userID: String?) -> Bool {
        userID != nil && owner?.id == userID
    }

    /// `spotify:playlist:…`, which opens the Spotify app.
    var spotifyAppURL: URL? { URL(string: uri) }

    /// The same playlist on the web, for when the Spotify app isn't installed.
    var webURL: URL? { URL(string: "https://open.spotify.com/playlist/\(id)") }

    /// The description as text: Spotify sends it HTML-escaped (`&#x27;`, `&amp;`) and
    /// sometimes with links.
    var plainDescription: String? {
        description.map(Self.plainText(fromHTML:)).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func plainText(fromHTML html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let named = ["&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for (entity, character) in named {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        // Numeric entities: `&#39;` and `&#x27;`.
        while let range = text.range(of: "&#x?[0-9A-Fa-f]+;", options: .regularExpression) {
            let entity = text[range].dropFirst(2).dropLast()
            let isHex = entity.first == "x" || entity.first == "X"
            let value = UInt32(isHex ? String(entity.dropFirst()) : String(entity), radix: isHex ? 16 : 10)
            text.replaceSubrange(range, with: value.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
        }
        // Last, so `&amp;lt;` becomes `&lt;` rather than `<`.
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `text` escaped the way Spotify sends descriptions, for `plainText(fromHTML:)` to turn
    /// back into what was typed.
    static func html(fromPlainText text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// The playlist once Spotify has `change`.
    func applying(_ change: PlaylistDetailsChange) -> SimplifiedPlaylist {
        var playlist = self
        if let name = change.name { playlist.name = name }
        if let description = change.description {
            playlist.description = description.isEmpty ? nil : Self.html(fromPlainText: description)
        }
        if let isPublic = change.isPublic { playlist.isPublic = isPublic }
        return playlist
    }
}

extension PlaylistItem {
    /// What to hand Spotify to remove this entry; `nil` for removed songs and local files,
    /// which the Web API can't remove.
    var removableURI: String? {
        guard !isLocal, let uri = item?.uri, !uri.hasPrefix("spotify:local:") else { return nil }
        return uri
    }

    var durationMs: Int {
        switch item {
        case .track(let track): return track.durationMs
        case .episode(let episode): return episode.durationMs
        case nil: return 0
        }
    }
}
