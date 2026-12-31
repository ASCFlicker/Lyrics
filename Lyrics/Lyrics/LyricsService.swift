import Foundation

actor LyricsService {
    static let shared = LyricsService()

    /// Saved synced lyrics are used this long before LRCLIB is asked again; they rarely change.
    private static let syncedMaxAge: TimeInterval = 90 * 24 * 60 * 60
    /// Saved plain or instrumental lyrics are checked again sooner, as someone may have synced them,
    /// and so are ones found by search alone, which may not be the best copy.
    private static let plainMaxAge: TimeInterval = 7 * 24 * 60 * 60
    /// How long a refresh of saved lyrics may take in all before settling for them, rather than
    /// the system's 60 s per request while lyrics already on the device wait to show.
    private static let refreshTimeout: TimeInterval = 5

    /// After a check of saved lyrics fails, they're used this long before another try, which may
    /// keep them waiting for a few seconds.
    private static let retryDelay: TimeInterval = 10 * 60

    /// Lyrics already looked up since the app opened, which may be weeks ago on a Mac, so they
    /// get as old as saved ones do.
    private var cache: [String: (lines: [LyricLine], freshUntil: Date)] = [:]
    private let session: URLSession
    private let store: LyricsCache
    private let now: @Sendable () -> Date

    /// Tests pass a stubbed `session`, and a `store` and clock of their own.
    init(session: URLSession = .lyrics, store: LyricsCache = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.store = store
        self.now = now
    }

    /// What LRCLIB has for a song.
    private struct Found {
        let lines: [LyricLine]
        /// The exact lookup failed, so these are only search's best.
        var exactLookupFailed = false
    }

    func lyrics(for track: Track) async throws -> [LyricLine] {
        #if DEBUG
        if track.id == DemoSong.track.id { return DemoSong.lines }
        #endif
        let key = "\(track.id)|\(track.name)|\(track.artistNames)|\(track.durationSeconds)"
        if let cached = cache[key], now() < cached.freshUntil {
            return cached.lines
        }
        let saved = await store.savedLines(for: track.id)
        if let saved {
            let freshUntil = Self.freshUntil(saved.lines, savedAt: saved.savedAt, exactLookupFailed: saved.exactLookupFailed)
            if now() < freshUntil {
                cache[key] = (saved.lines, freshUntil)
                return saved.lines
            }
        }

        // Synced lyrics, or an exact match, are kept when only part of the check works. Search's
        // unsynced guess isn't better than an exact match found now, and nor is an instrumental mark,
        // which is sometimes a mistake.
        let isWorthKeeping = saved?.lines.first?.isSynced == true
            || (saved?.exactLookupFailed == false && saved?.lines != [.instrumental])
        let found: Found
        do {
            if saved == nil {
                found = try await fetch(track: track, timeout: nil, refreshing: false)
            } else {
                found = try await fetch(track: track, within: Self.refreshTimeout, refreshing: isWorthKeeping)
            }
        } catch {
            // A skip or Try Again cancelled this load, which says nothing about LRCLIB; keeping the
            // saved lines here would skip their refresh for the rest of the session.
            if Task.isCancelled || error.isCancellation {
                throw error
            }
            // Saved lyrics that are due a refresh still beat none, whatever went wrong.
            guard let saved else { throw error }
            cache[key] = (saved.lines, now().addingTimeInterval(Self.retryDelay))
            return saved.lines
        }
        if let saved, Self.keeps(saved.lines, exactLookupFailed: saved.exactLookupFailed, over: found) {
            // Counted as checked. A lookup that failed says nothing about where they came from.
            let exactLookupFailed = found.exactLookupFailed ? saved.exactLookupFailed : false
            keep(saved.lines, for: key, exactLookupFailed: exactLookupFailed)
            await store.setLines(saved.lines, for: track.id, exactLookupFailed: exactLookupFailed)
            return saved.lines
        }
        keep(found.lines, for: key, exactLookupFailed: found.exactLookupFailed)
        await store.setLines(found.lines, for: track.id, exactLookupFailed: found.exactLookupFailed)
        return found.lines
    }

    /// Whether lyrics saved earlier are better than the ones just found. They don't go bad.
    private static func keeps(_ saved: [LyricLine], exactLookupFailed: Bool?, over found: Found) -> Bool {
        guard saved.first?.isSynced == true else {
            // An exact match, against search's best while the exact lookup is down.
            return !saved.isEmpty && exactLookupFailed == false
                && found.exactLookupFailed && found.lines.first?.isSynced != true
        }
        // The search that found the synced copy failed, or missed it this time.
        guard found.lines.first?.isSynced == true else { return true }
        // Only search's best, which may be timed for another version, against what may be an exact
        // match.
        guard found.exactLookupFailed, exactLookupFailed != true else { return false }
        // Unless that isn't known, and they look like a romanized copy of the song.
        let isRomanized = Romanizer.isInNonLatinScript(found.lines) && !Romanizer.isInNonLatinScript(saved)
        return !(exactLookupFailed == nil && isRomanized)
    }

    private func keep(_ lines: [LyricLine], for key: String, exactLookupFailed: Bool?) {
        cache[key] = (lines, Self.freshUntil(lines, savedAt: now(), exactLookupFailed: exactLookupFailed))
    }

    /// Whether lyrics saved `savedAt` can be used as they are, without asking LRCLIB again.
    static func isFresh(_ lines: [LyricLine], savedAt: Date?, exactLookupFailed: Bool?) -> Bool {
        Date() < freshUntil(lines, savedAt: savedAt, exactLookupFailed: exactLookupFailed)
    }

    /// Until when lyrics saved `savedAt` can be used without asking LRCLIB again.
    private static func freshUntil(_ lines: [LyricLine], savedAt: Date?, exactLookupFailed: Bool?) -> Date {
        // Saved before dates were kept, by a parser that dropped the empty lines marking where a
        // line ends (and with them instrumental breaks), so fetched once more.
        guard let savedAt else { return .distantPast }
        let isSynced = lines.contains { $0.isSynced }
        // Songs saved before this was kept may be a romanized copy that search picked for a song in
        // another script, which would look like any other lyrics in Latin script.
        let mayNotBeBest = exactLookupFailed ?? !Romanizer.isInNonLatinScript(lines)
        return savedAt.addingTimeInterval(isSynced && !mayNotBeBest ? syncedMaxAge : plainMaxAge)
    }

    /// `fetch(track:timeout:)`, given up on after `seconds` in all. A fetch can take a few requests,
    /// and a request's timeout only counts time without data, so per-request limits alone could
    /// keep saved lyrics waiting far longer.
    private func fetch(track: Track, within seconds: TimeInterval, refreshing: Bool) async throws -> Found {
        try await withThrowingTaskGroup(of: Found.self) { group in
            group.addTask { try await self.fetch(track: track, timeout: seconds, refreshing: refreshing) }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw URLError(.timedOut)
            }
            // Whichever finishes first decides; the other is cancelled.
            defer { group.cancelAll() }
            guard let found = try await group.next() else { throw URLError(.timedOut) }
            return found
        }
    }

    /// `timeout` limits each request, or nil for the system's default.
    private func fetch(track: Track, timeout: TimeInterval?, refreshing: Bool) async throws -> Found {
        // /api/get is often overloaded (503) while /api/search still answers,
        // so a failed exact lookup falls through to search.
        var unsynced: [LyricLine]?
        // One of the user's own files without an artist can't be looked up exactly, so what search
        // finds for it is a guess to check again before long.
        var exactLookupFailed = Self.artist(of: track) == nil
        do {
            if let record = try await fetchExact(track: track, timeout: timeout), let exact = Self.lines(from: record) {
                if exact.first?.isSynced == true {
                    return Found(lines: exact)
                }
                // Only plain lyrics, or marked as an instrumental, which is sometimes a mistake.
                // Another record of this song (another album, say) may be synced.
                unsynced = exact
            }
        } catch {
            if Task.isCancelled || error.isCancellation { throw error }
            // Search has the say now: its lyrics, its error, or "not found" if it answers with none.
            exactLookupFailed = true
        }

        // Plain lyrics still say what script the song is in. (In Latin script they may be a romanized
        // copy themselves.)
        let isNonLatin = unsynced.map(Romanizer.isInNonLatinScript) ?? false
        var searched: [LyricLine]?
        do {
            searched = try await search(track: track, title: track.name, isNonLatin: isNonLatin, timeout: timeout)
        } catch {
            // A cancelled load returns nothing, so its unchecked lyrics aren't saved as checked.
            // A refresh whose search failed throws so `lyrics(for:)` keeps saved lyrics without
            // resetting their refresh date or marking an uncertain synced copy as exact.
            if let unsynced, Self.shouldReturnExactUnsyncedOnSearchFailure(refreshing: refreshing, isCancelled: Task.isCancelled, error: error) {
                return Found(lines: unsynced)
            }
            throw error
        }

        if let unsynced {
            // Search's best is only worth more than the exact match when it's synced.
            if let searched, searched.first?.isSynced == true { return Found(lines: searched) }
            return Found(lines: unsynced)
        }
        if searched == nil, let title = Self.baseTitle(of: track.name) {
            // Nobody added this version, but the song itself may be there at the same length.
            searched = try await search(track: track, title: title, timeout: timeout)
        }
        guard let searched else { throw LyricsError.notFound }
        return Found(lines: searched, exactLookupFailed: exactLookupFailed)
    }

    nonisolated static func shouldReturnExactUnsyncedOnSearchFailure(
        refreshing: Bool,
        isCancelled: Bool,
        error: any Error
    ) -> Bool {
        !refreshing && !isCancelled && !error.isCancellation
    }

    nonisolated static func matchesDuration(_ record: LRCLIBRecord, targetSeconds: Double) -> Bool {
        guard let duration = record.duration else { return false }
        return abs(duration - targetSeconds) <= 3
    }

    /// The artist LRCLIB is asked for; nil for one of the user's own files without an artist tag,
    /// whose artist has an empty name.
    private static func artist(of track: Track) -> String? {
        track.artists.map { $0.name.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    /// LRCLIB's record for exactly this song, or nil if it has none.
    private func fetchExact(track: Track, timeout: TimeInterval?) async throws -> LRCLIBRecord? {
        // LRCLIB refuses a lookup without an artist.
        guard let artist = Self.artist(of: track) else { return nil }
        var components = URLComponents(string: "https://lrclib.net/api/get")!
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

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.badResponse }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw LyricsError.server(http.statusCode)
        }

        return try JSONDecoder().decode(LRCLIBRecord.self, from: data)
    }

    /// The best lyrics LRCLIB's search has for `track` under `title`, or nil when it has none.
    /// `isNonLatin` when the song is known to be in another script.
    private func search(track: Track, title: String, isNonLatin: Bool = false, timeout: TimeInterval?) async throws -> [LyricLine]? {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        let artist = Self.artist(of: track)
        var queryItems = [URLQueryItem(name: "track_name", value: title)]
        if let artist {
            queryItems.append(URLQueryItem(name: "artist_name", value: artist))
        }
        components.queryItems = queryItems
        components.encodePlusSigns()

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Lyrics/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let timeout { request.timeoutInterval = timeout }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw LyricsError.server(http.statusCode)
        }

        var records = try JSONDecoder().decode([LRCLIBRecord].self, from: data)
        // Search also turns up other versions (live, remixes, covers) and other songs with similar
        // titles; only trust ones as long as this song, as /api/get does.
        let seconds = Double(track.durationMs) / 1000
        records.removeAll { !Self.matchesDuration($0, targetSeconds: seconds) }
        if artist == nil {
            records = Self.recordsOfOnlySong(titled: title, in: records)
        }
        return Self.bestLines(in: records, isNonLatin: isNonLatin)
    }

    /// The best lyrics in `records`: synced if any are, else plain (or instrumental); nil when none
    /// has any. For a song known to be in another script (`isNonLatin`), a synced copy in one.
    static func bestLines(in records: [LRCLIBRecord], isNonLatin: Bool = false) -> [LyricLine]? {
        var remainingSynced = 0
        for record in records where record.instrumental != true && record.syncedLyrics?.isEmpty == false {
            remainingSynced += 1
        }

        if remainingSynced > 0 {
            if isNonLatin {
                var firstSynced: [LyricLine]?
                for record in records {
                    guard record.instrumental != true, let synced = record.syncedLyrics, !synced.isEmpty else {
                        continue
                    }
                    remainingSynced -= 1
                    guard let parsed = syncedLines(from: synced) else { continue }
                    if firstSynced == nil {
                        if remainingSynced == 0 { return parsed }
                        firstSynced = parsed
                    }
                    if Romanizer.isInNonLatinScript(parsed) { return parsed }
                }
                if let firstSynced { return firstSynced }
            } else {
                var picker = UsualScriptPicker()
                for record in records {
                    guard record.instrumental != true, let synced = record.syncedLyrics, !synced.isEmpty else {
                        continue
                    }
                    remainingSynced -= 1
                    guard let parsed = syncedLines(from: synced) else { continue }
                    if let winner = picker.add(parsed, remaining: remainingSynced) { return winner }
                }
                if let winner = picker.winner() { return winner }
            }
        }

        // An instrumental mark has no script. Search lists the best match first, so there it counts.
        var remainingPlain = 0
        for record in records where record.instrumental != true && record.plainLyrics?.isEmpty == false {
            remainingPlain += 1
        }

        var picker = UsualScriptPicker()
        for record in records {
            if record.instrumental == true {
                if picker.first == nil { return [.instrumental] }
                continue
            }
            guard let plain = record.plainLyrics, !plain.isEmpty else { continue }
            remainingPlain -= 1
            let plainLines = LRCParser.plainLines(plain)
            guard !plainLines.isEmpty else { continue }
            if plainLines == [.instrumental] {
                if picker.first == nil { return plainLines }
                continue
            }
            if let winner = picker.add(plainLines, remaining: remainingPlain) { return winner }
        }
        return picker.winner()
    }

    /// Tracks counts and the first copy of each script without keeping every candidate or parsing
    /// past a clinched majority. Ties go to the first copy seen.
    private struct UsualScriptPicker {
        var first: [LyricLine]?
        private var firstIsNonLatin = false
        private var firstNonLatin: [LyricLine]?
        private var firstLatin: [LyricLine]?
        private var nonLatinCount = 0
        private var latinCount = 0

        mutating func add(_ copy: [LyricLine], remaining: Int) -> [LyricLine]? {
            // With at most one candidate left, the first copy wins outright or on a 1–1 tie.
            if first == nil && remaining <= 1 {
                first = copy
                return copy
            }
            let isNonLatin = Romanizer.isInNonLatinScript(copy)
            if first == nil {
                first = copy
                firstIsNonLatin = isNonLatin
            }
            if isNonLatin {
                if firstNonLatin == nil { firstNonLatin = copy }
                nonLatinCount += 1
            } else {
                if firstLatin == nil { firstLatin = copy }
                latinCount += 1
            }

            // Ties go to `first`, so its script only needs >= the other's maximum possible count.
            if firstIsNonLatin {
                if nonLatinCount >= latinCount + remaining { return firstNonLatin }
                if latinCount > nonLatinCount + remaining { return firstLatin }
            } else {
                if latinCount >= nonLatinCount + remaining { return firstLatin }
                if nonLatinCount > latinCount + remaining { return firstNonLatin }
            }
            return nil
        }

        func winner() -> [LyricLine]? {
            if nonLatinCount == latinCount { return first }
            return nonLatinCount > latinCount ? firstNonLatin : firstLatin
        }
    }

    /// The `records` with exactly this title, if they're all by one artist. Without the artist to go
    /// by, different songs share a title, and any one of them could be the wrong song.
    static func recordsOfOnlySong(titled title: String, in records: [LRCLIBRecord]) -> [LRCLIBRecord] {
        func key(_ text: String?) -> String {
            (text ?? "")
                .trimmingCharacters(in: .whitespaces)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        }
        let titled = records.filter { key($0.trackName) == key(title) }
        return Set(titled.map { key($0.artistName) }).count == 1 ? titled : []
    }

    /// `title` without a note at its end about the version ("Easterly - 2009 Remaster") or the
    /// guests ("(feat. …)"), which LRCLIB may only have the song without; nil when it has neither.
    static func baseTitle(of title: String) -> String? {
        var base = title
        // The last dash, as the song's own title may have one too.
        if let dash = title.range(of: " - ", options: .backwards), isVersionNote(title[dash.upperBound...]) {
            base = String(title[..<dash.lowerBound])
        }
        base = base
            .replacingOccurrences(
                of: #"\s*[(\[](?:feat|ft|featuring)\b[^)\]]*[)\]]\s*$"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            .trimmingCharacters(in: .whitespaces)
        return base.isEmpty || base == title ? nil : base
    }

    /// Whether `note`, the end of a title, names a version of a song that's sung the same.
    private static func isVersionNote(_ note: Substring) -> Bool {
        func words(in text: some StringProtocol) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let all = words(in: note)
        // Soundtracks: "From "…"", "From the Motion Picture". The film's own name can have any word.
        if all.first == "from" {
            let unquoted = note.replacingOccurrences(of: #"["“”][^"“”]*["“”]"#, with: " ", options: .regularExpression)
            return !words(in: unquoted).contains { otherLyricsWords.contains($0) }
        }
        guard !all.contains(where: { otherLyricsWords.contains($0) }) else { return false }
        // Any language can be before "Version", so there the other words have to be known.
        if all.contains("version") {
            return all.allSatisfy { sameLyricsWords.contains($0) || $0.hasPrefix("remaster") || $0.first?.isNumber == true }
        }
        return all.contains { $0.hasPrefix("remaster") || versionWords.contains($0) }
    }

    private static let versionWords: Set = ["edit", "mix", "mono", "stereo"]
    /// What a "Version" can be called when it's sung the same: "Single Version",
    /// "12'' Version / 2012 Remaster", "Album Version (Explicit)".
    private static let sameLyricsWords: Set = [
        "version", "edit", "mix", "mono", "stereo", "single", "album", "radio", "original", "extended",
        "explicit", "clean", "anniversary", "edition", "lp", "ep", "full", "length", "long", "short",
        "inch", "us", "uk", "the"
    ]
    /// Versions whose words or timing differ, even at the same length: "Live / 2009 Remaster",
    /// "Instrumental", "Japanese".
    private static let otherLyricsWords: Set = [
        "live", "demo", "remix", "instrumental", "inst", "karaoke", "vocal", "dub", "cappella", "acapella", "acappella",
        "english", "japanese", "korean", "chinese", "mandarin", "cantonese",
        "spanish", "french", "german", "italian", "portuguese"
    ]

    private static func syncedLines(from synced: String) -> [LyricLine]? {
        let parsed = LRCParser.parse(synced)
        // With only "♪" there's nothing to show, though the plain lyrics may have words.
        return LRCParser.markingNoteBreaks(parsed).isEmpty ? nil : parsed
    }

    private static func lines(from record: LRCLIBRecord) -> [LyricLine]? {
        if record.instrumental == true {
            return [.instrumental]
        }
        if let synced = record.syncedLyrics, !synced.isEmpty, let parsed = syncedLines(from: synced) {
            return parsed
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
