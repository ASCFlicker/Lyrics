import Foundation
import OSLog

/// Romanized lyrics from NetEase Cloud Music (music.163.com). Its romanization knows things
/// on-device transforms don't, such as Cantonese readings for Cantonese songs.
///
/// These are NetEase's public web endpoints, not a documented API, so every failure falls
/// back quietly to on-device romanization.
actor NetEaseLyricsService {
    static let shared = NetEaseLyricsService()

    private let logger = Logger(subsystem: "lyrics.app", category: "NetEase")
    /// A NetEase lyric line: its `matchKey` and romanization, in song order.
    struct RomanizedLine: Equatable, Codable {
        let key: String
        let romanized: String
    }

    /// A saved "NetEase has none" is looked up again after this long, as NetEase may have added
    /// a romanization since.
    private static let noneMaxAge: TimeInterval = 7 * 24 * 60 * 60

    /// Spotify track id → NetEase's romanized lines, with when they were looked up.
    private var cache: [String: (lines: [RomanizedLine], savedAt: Date?)] = [:]

    /// NetEase romanization for `lines`, keyed by line id. Lines are matched by text rather
    /// than timestamp, since LRCLIB and NetEase time (and split) their lyrics differently.
    func romanization(for track: Track, lines: [LyricLine]) async -> [Int: String] {
        let netEase: [RomanizedLine]
        if let cached = cache[track.id], !Self.shouldLookUpAgain(cached.lines, savedAt: cached.savedAt) {
            netEase = cached.lines
        } else if let saved = await LyricsCache.shared.savedNetEase(for: track.id),
                  !Self.shouldLookUpAgain(saved.lines, savedAt: saved.savedAt) {
            netEase = saved.lines
            cache[track.id] = saved
        } else {
            do {
                if let songID = try await songID(for: track) {
                    netEase = try await romanizedLines(songID: songID)
                } else {
                    netEase = []
                }
            } catch {
                // Not saved, so the next play asks again.
                logger.error("NetEase lookup failed: \(error.localizedDescription, privacy: .public)")
                return [:]
            }
            cache[track.id] = (netEase, Date())
            await LyricsCache.shared.setNetEase(netEase, for: track.id)
        }

        return Self.romanizations(for: lines, using: netEase)
    }

    /// Whether a saved lookup should be made again: only "NetEase has none", once it's
    /// `noneMaxAge` old or from before dates were kept.
    private static func shouldLookUpAgain(_ lines: [RomanizedLine], savedAt: Date?) -> Bool {
        guard lines.isEmpty else { return false }
        guard let savedAt else { return true }
        return Date().timeIntervalSince(savedAt) >= noneMaxAge
    }

    static func romanizations(for lines: [LyricLine], using netEase: [RomanizedLine]) -> [Int: String] {
        guard !netEase.isEmpty, !lines.isEmpty else { return [:] }

        // The first occurrence wins, even if later readings differ.
        let exact = Dictionary(netEase.lazy.map { ($0.key, $0.romanized) }, uniquingKeysWith: { first, _ in first })
        // Repeated lyrics can reuse the entire match, including misses. Keep distinct scalar
        // sequences separate until after the Traditional-to-Simplified transform.
        var matches: [Data: String?] = [:]
        var result: [Int: String] = [:]
        for line in lines {
            let raw = Data(line.text.utf8)
            let match: String?
            if let cached = matches[raw] {
                match = cached
            } else {
                let key = matchKey(line.text)
                match = key.isEmpty ? nil : exact[key] ?? partialMatch(key: key, using: netEase)
                matches.updateValue(match, forKey: raw)
            }
            if let match { result[line.id] = match }
        }
        return result
    }

    static func romanize(key: String, using lines: [RomanizedLine]) -> String? {
        lines.first { $0.key == key }?.romanized ?? partialMatch(key: key, using: lines)
    }

    /// NetEase may split a line more finely, or include it in a longer line with exactly
    /// one romanized syllable per character, as in Chinese.
    private static func partialMatch(key: String, using lines: [RomanizedLine]) -> String? {
        for start in lines.indices where !lines[start].key.isEmpty && key.hasPrefix(lines[start].key) {
            var joined = ""
            var parts: [String] = []
            for line in lines[start...] {
                guard !line.key.isEmpty else { break }
                joined += line.key
                parts.append(line.romanized)
                if joined == key { return parts.joined(separator: " ") }
                if !key.hasPrefix(joined) { break }
            }
        }

        for line in lines {
            guard let range = line.key.range(of: key) else { continue }
            let syllables = line.romanized.split(separator: " ")
            guard syllables.count == line.key.count else { continue }
            let offset = line.key.distance(from: line.key.startIndex, to: range.lowerBound)
            let length = line.key.distance(from: range.lowerBound, to: range.upperBound)
            guard offset + length <= syllables.count else { continue }
            return syllables[offset ..< offset + length].joined(separator: " ")
        }
        return nil
    }

    // MARK: Requests

    private func songID(for track: Track) async throws -> Int? {
        // `cloudsearch/pc` gives stable, relevant results; `search/get` often returns unrelated chart songs.
        var components = URLComponents(string: "https://music.163.com/api/cloudsearch/pc")!
        components.queryItems = [
            URLQueryItem(name: "s", value: "\(track.name) \(track.artists.first?.name ?? "")"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "10")
        ]
        components.encodePlusSigns()
        let response: SearchResponse = try await get(components.url!)
        // Require a matching length so remixes and live versions are skipped, and prefer a
        // matching title. A wrong pick is still caught later: its lines won't match the lyrics.
        let candidates = (response.result?.songs ?? []).filter { Self.matchesDuration($0.dt, of: track) }
        let title = Self.matchKey(track.name)
        let titled = candidates.first { song in
            let name = Self.matchKey(song.name)
            return !name.isEmpty && (name.contains(title) || title.contains(name))
        }
        return (titled ?? candidates.first)?.id
    }

    static func matchesDuration(_ ms: Int, of track: Track) -> Bool {
        // No song is longer than a day, and a number out of range would crash the subtraction.
        (0...86_400_000).contains(ms) && abs(ms - track.durationMs) <= 3000
    }

    private func romanizedLines(songID: Int) async throws -> [RomanizedLine] {
        var components = URLComponents(string: "https://music.163.com/api/song/lyric")!
        components.queryItems = [
            URLQueryItem(name: "id", value: String(songID)),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "rv", value: "-1")
        ]
        let response: LyricResponse = try await get(components.url!)
        guard
            let original = response.lrc?.lyric,
            let romanized = response.romalrc?.lyric,
            !romanized.isEmpty
        else {
            return []
        }

        // Romanized lines carry the same timestamps as NetEase's original lines, give or take
        // rounding (one may say .345 where the other says .34), so the nearest one is taken.
        let romanizations = LRCParser.parse(romanized).map { (ms: Self.milliseconds($0.time), text: $0.text) }
        return LRCParser.parse(original).compactMap { line in
            let key = Self.matchKey(line.text)
            let ms = Self.milliseconds(line.time)
            guard
                !key.isEmpty,
                let nearest = romanizations.min(by: { abs($0.ms - ms) < abs($1.ms - ms) }),
                abs(nearest.ms - ms) <= 50
            else {
                return nil
            }
            return RomanizedLine(key: key, romanized: nearest.text)
        }
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        // NetEase rejects requests without a browser-like user agent.
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.lyrics.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        // Rate limits and bot checks come back as HTTP 200 with an error `code`. Failing them
        // means the song is asked about again later, rather than saved as having no romanization.
        if let code = (try? JSONDecoder().decode(Status.self, from: data))?.code, code != 200 {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Matching

    private static func milliseconds(_ time: TimeInterval) -> Int {
        Int((time * 1000).rounded())
    }

    /// Text key that survives differences between sources: case, spacing, punctuation, and
    /// Traditional vs Simplified Chinese (NetEase usually stores Simplified).
    static func matchKey(_ text: String) -> String {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        return String(String.UnicodeScalarView(
            simplified.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        ))
    }
}

/// The status every NetEase response carries; 200 when it worked.
private struct Status: Decodable {
    let code: Int?
}

private struct SearchResponse: Decodable {
    struct Result: Decodable {
        let songs: [Song]?
    }

    struct Song: Decodable {
        let id: Int
        let name: String
        /// Length in milliseconds.
        let dt: Int
    }

    let result: Result?
}

private struct LyricResponse: Decodable {
    struct Lyric: Decodable {
        let lyric: String?
    }

    let lrc: Lyric?
    let romalrc: Lyric?
}
