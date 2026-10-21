import Foundation

actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: [LyricLine]] = [:]

    func lyrics(for track: Track) async throws -> [LyricLine] {
        #if DEBUG
        if track.id == DemoSong.track.id { return DemoSong.lines }
        #endif
        let key = "\(track.id)|\(track.name)|\(track.artistNames)|\(track.durationSeconds)"
        if let cached = cache[key] {
            return cached
        }
        if let saved = await LyricsCache.shared.lines(for: track.id) {
            cache[key] = saved
            return saved
        }

        let fetched = try await fetch(track: track)
        cache[key] = fetched
        await LyricsCache.shared.setLines(fetched, for: track.id)
        return fetched
    }

    private func fetch(track: Track) async throws -> [LyricLine] {
        // /api/get is often overloaded (503) while /api/search still answers,
        // so a failed exact lookup falls through to search.
        var lastError: Error?
        do {
            if let synced = try await fetchExact(track: track) {
                return synced
            }
        } catch {
            lastError = error
        }

        do {
            if let searched = try await search(track: track) {
                return searched
            }
        } catch {
            lastError = error
        }

        throw lastError ?? LyricsError.notFound
    }

    private func fetchExact(track: Track) async throws -> [LyricLine]? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        let artist = track.artists.first?.name ?? track.artistNames
        components.queryItems = [
            URLQueryItem(name: "track_name", value: track.name),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "album_name", value: track.album.name),
            URLQueryItem(name: "duration", value: String(track.durationSeconds))
        ]
        components.encodePlusSigns()

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Lyrics/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.badResponse }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw LyricsError.server(http.statusCode)
        }

        let record = try JSONDecoder().decode(LRCLIBRecord.self, from: data)
        return lines(from: record)
    }

    private func search(track: Track) async throws -> [LyricLine]? {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        let artist = track.artists.first?.name ?? track.artistNames
        components.queryItems = [
            URLQueryItem(name: "track_name", value: track.name),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        components.encodePlusSigns()

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Lyrics/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw LyricsError.server(http.statusCode)
        }

        let records = try JSONDecoder().decode([LRCLIBRecord].self, from: data)
        // Search also turns up other versions (live, remixes, covers) and other songs with similar
        // titles; only trust ones as long as this song, as /api/get does.
        let seconds = Double(track.durationMs) / 1000
        let sameLength = records.filter { abs(($0.duration ?? 0) - seconds) <= 3 }
        guard let best = sameLength.first(where: { $0.syncedLyrics != nil }) ?? sameLength.first else {
            return nil
        }
        return lines(from: best)
    }

    private func lines(from record: LRCLIBRecord) -> [LyricLine]? {
        if record.instrumental == true {
            return [LyricLine(id: 0, time: 0, text: "Instrumental", isSynced: false)]
        }
        if let synced = record.syncedLyrics, !synced.isEmpty {
            let parsed = LRCParser.parse(synced)
            if !parsed.isEmpty { return parsed }
        }
        if let plain = record.plainLyrics {
            // Whitespace-only lyrics have no lines, which would be saved as "No lyrics" for good.
            let plainLines = LRCParser.plainLines(plain)
            if !plainLines.isEmpty { return plainLines }
        }
        return nil
    }
}

extension URLComponents {
    /// `URLComponents` leaves `+` as is in query values, but servers read it as a space, so
    /// "Florence + The Machine" would arrive as "Florence   The Machine".
    mutating func encodePlusSigns() {
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
}

struct LRCLIBRecord: Decodable {
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?
}

enum LyricsError: LocalizedError {
    case notFound
    case badResponse
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .notFound: return "No lyrics found for this track"
        case .badResponse: return "Bad lyrics response"
        case .server(let code): return "Lyrics server error \(code)"
        }
    }
}
