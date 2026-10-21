import Foundation

actor LyricsService {
    static let shared = LyricsService()

    /// Saved synced lyrics are used this long before LRCLIB is asked again; they rarely change.
    private static let syncedMaxAge: TimeInterval = 90 * 24 * 60 * 60
    /// Saved plain or instrumental lyrics are checked again sooner, as someone may have synced them.
    private static let plainMaxAge: TimeInterval = 7 * 24 * 60 * 60
    /// How long a refresh of saved lyrics may take in all before settling for them, rather than
    /// the system's 60 s per request while lyrics already on the device wait to show.
    private static let refreshTimeout: TimeInterval = 5

    private var cache: [String: [LyricLine]] = [:]

    func lyrics(for track: Track) async throws -> [LyricLine] {
        #if DEBUG
        if track.id == DemoSong.track.id { return DemoSong.lines }
        #endif
        let key = "\(track.id)|\(track.name)|\(track.artistNames)|\(track.durationSeconds)"
        if let cached = cache[key] {
            return cached
        }
        let saved = await LyricsCache.shared.savedLines(for: track.id)
        if let saved, Self.isFresh(saved.lines, savedAt: saved.savedAt) {
            cache[key] = saved.lines
            return saved.lines
        }

        let fetched: [LyricLine]
        do {
            if saved == nil {
                fetched = try await fetch(track: track, timeout: nil)
            } else {
                fetched = try await fetch(track: track, within: Self.refreshTimeout)
            }
        } catch {
            // A skip or Try Again cancelled this load, which says nothing about LRCLIB; keeping the
            // saved lines here would skip their refresh for the rest of the session.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            // Saved lyrics that are due a refresh still beat none, whatever went wrong.
            guard let saved else { throw error }
            cache[key] = saved.lines
            return saved.lines
        }
        if let saved, saved.lines.first?.isSynced == true, fetched.first?.isSynced != true {
            // Plain lyrics come back when the search that found the synced copy fails or misses it
            // this time; synced lyrics don't go bad, so keep them and count them as checked.
            cache[key] = saved.lines
            await LyricsCache.shared.setLines(saved.lines, for: track.id)
            return saved.lines
        }
        cache[key] = fetched
        await LyricsCache.shared.setLines(fetched, for: track.id)
        return fetched
    }

    /// Whether saved lyrics can be used as they are, without asking LRCLIB again.
    private static func isFresh(_ lines: [LyricLine], savedAt: Date?) -> Bool {
        // Saved before dates were kept, by a parser that dropped the empty lines marking where a
        // line ends (and with them instrumental breaks), so fetched once more.
        guard let savedAt else { return false }
        let isSynced = lines.contains { $0.isSynced }
        return Date().timeIntervalSince(savedAt) < (isSynced ? syncedMaxAge : plainMaxAge)
    }

    /// `fetch(track:timeout:)`, given up on after `seconds` in all. A fetch can take two requests,
    /// and a request's timeout only counts time without data, so per-request limits alone could
    /// keep saved lyrics waiting far longer.
    private func fetch(track: Track, within seconds: TimeInterval) async throws -> [LyricLine] {
        try await withThrowingTaskGroup(of: [LyricLine].self) { group in
            group.addTask { try await self.fetch(track: track, timeout: seconds) }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw URLError(.timedOut)
            }
            // Whichever finishes first decides; the other is cancelled.
            defer { group.cancelAll() }
            guard let lines = try await group.next() else { throw URLError(.timedOut) }
            return lines
        }
    }

    /// `timeout` limits each request, or nil for the system's default.
    private func fetch(track: Track, timeout: TimeInterval?) async throws -> [LyricLine] {
        // /api/get is often overloaded (503) while /api/search still answers,
        // so a failed exact lookup falls through to search.
        var plain: [LyricLine]?
        do {
            if let record = try await fetchExact(track: track, timeout: timeout), let exact = lines(from: record) {
                if exact.first?.isSynced == true || record.instrumental == true {
                    return exact
                }
                // Only plain lyrics, but another record of this song (another album, say) may be synced.
                plain = exact
            }
        } catch {
            // Search has the say now: its lyrics, its error, or "not found" if it answers with none.
        }

        let searched: [LyricLine]?
        do {
            searched = try await search(track: track, timeout: timeout)
        } catch {
            // A cancelled load returns nothing, so its unchecked plain lyrics aren't saved as checked.
            if let plain, !Task.isCancelled { return plain }
            throw error
        }

        if let plain {
            // Search's best is only worth more than the exact match's plain lyrics when it's synced.
            if let searched, searched.first?.isSynced == true { return searched }
            return plain
        }
        guard let searched else { throw LyricsError.notFound }
        return searched
    }

    /// LRCLIB's record for exactly this song, or nil if it has none.
    private func fetchExact(track: Track, timeout: TimeInterval?) async throws -> LRCLIBRecord? {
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
        if let timeout { request.timeoutInterval = timeout }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.badResponse }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw LyricsError.server(http.statusCode)
        }

        return try JSONDecoder().decode(LRCLIBRecord.self, from: data)
    }

    /// The best lyrics among search results as long as the song: synced if any are, else plain
    /// (or instrumental); nil when none has any.
    private func search(track: Track, timeout: TimeInterval?) async throws -> [LyricLine]? {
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
        if let timeout { request.timeoutInterval = timeout }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw LyricsError.server(http.statusCode)
        }

        let records = try JSONDecoder().decode([LRCLIBRecord].self, from: data)
        // Search also turns up other versions (live, remixes, covers) and other songs with similar
        // titles; only trust ones as long as this song, as /api/get does.
        let seconds = Double(track.durationMs) / 1000
        let usable = records
            .filter { abs(($0.duration ?? 0) - seconds) <= 3 }
            .compactMap { lines(from: $0) }
        return usable.first { $0.first?.isSynced == true } ?? usable.first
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
