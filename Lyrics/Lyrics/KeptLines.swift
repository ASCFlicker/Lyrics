import Foundation

/// A line of a song that its listener wanted to keep, or a few that go together.
struct KeptLine: Codable, Hashable, Identifiable {
    /// A row for each line.
    let text: String
    /// Where in the song it's sung, in seconds; nil in lyrics without times.
    let time: TimeInterval?
    let trackURI: String
    let title: String
    let artist: String
    let albumID: String?
    let artworkURL: String?
    /// The color of the song's cover, which the line is written in.
    let ink: CoverInk?
    /// All of its colors, which it's written on.
    let wash: CoverWash?
    let keptAt: Date

    /// The words, wherever in the song they come back.
    var id: String { Self.id(text, trackURI: trackURI) }

    static func id(_ text: String, trackURI: String) -> String { "\(trackURI) \(text)" }

    /// `lines` is one at least.
    init(_ lines: [LyricLine], of track: Track, ink: CoverInk?, wash: CoverWash? = nil, at date: Date = .now) {
        text = lines.map(\.text).joined(separator: "\n")
        time = lines[0].isSynced ? lines[0].time : nil
        trackURI = track.playURI
        title = track.name
        artist = track.artistNames
        albumID = track.album.id
        artworkURL = track.artworkURL(fitting: 160)?.absoluteString
        self.ink = ink
        self.wash = wash
        keptAt = date
    }

    /// Where the words of `query` are in it, in any order, each the start of a word; nil without one of them.
    func ranges(of query: String) -> [Range<String.Index>]? {
        guard let words = Self.searchWords(query) else { return nil }
        return ranges(of: words)
    }

    fileprivate static func searchWords(_ query: String) -> [String]? {
        // An apostrophe is typed one way and written another.
        let words = query.split(whereSeparator: \.isWhitespace)
            .map { String($0.prefix { $0 != "'" && $0 != "’" }) }
            .filter { !$0.isEmpty }
        guard words.count > 1 || (words.first?.count ?? 0) > 1 else { return nil }
        return words
    }

    fileprivate func ranges(of words: [String]) -> [Range<String.Index>]? {
        var ranges: [Range<String.Index>] = []
        for word in words {
            var start = text.startIndex, found = false
            while let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
                // Japanese and Chinese have no spaces between theirs.
                let isStart = range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isLetter
                    || text[range].unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) }
                if isStart {
                    ranges.append(range)
                    found = true
                }
                start = range.upperBound
            }
            if !found { return nil }
        }
        return ranges
    }

    /// What it's written on, from edge to edge.
    var ground: CoverWash { wash ?? CoverWash((ink ?? .paper).card) }

    /// The words of each line.
    var parts: [String] { text.split(separator: "\n").map(String.init) }

    /// All of the other's lines are in it, in that order and with none between them.
    func contains(_ other: KeptLine) -> Bool { "\n\(text)\n".contains("\n\(other.text)\n") }

    /// Where playing from here starts. Rounded up, so that it's this line that's sung and not the
    /// one before it.
    var startMs: Int { time.map { Int(($0 * 1000).rounded(.up)) + 1 } ?? 0 }
}

struct FoundLine: Identifiable {
    let line: KeptLine
    let ranges: [Range<String.Index>]
    var id: KeptLine.ID { line.id }
}

/// The Library's own words: one of the lines kept, another each day.
enum TodaysLine {
    /// Long ones would take the screen from the list.
    static func of(_ lines: [KeptLine], on day: Date = .now) -> KeptLine? {
        let short = lines.indices.filter {
            let text = lines[$0].text
            guard !text.isEmpty, text.count <= 64 else { return false }
            // Most have no line breaks. For the rest, ignore empty rows just as parts does.
            return !text.utf8.contains(UInt8(ascii: "\n")) || text.split(separator: "\n").count == 1
        }
        guard !short.isEmpty else { return nil }
        // `ordinality(of: .day, in: .era)` counts them by GMT, and would change the line in the afternoon.
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: .distantPast), to: calendar.startOfDay(for: day)
        ).day ?? 0
        return lines[short[abs(days) % short.count]]
    }
}

/// The lines kept, newest first, on this device only.
@MainActor
@Observable
final class KeptLines {
    static let shared = KeptLines()

    private(set) var lines: [KeptLine] { didSet { index() } }
    /// Every line in them, the first ones and the last.
    private var ids: Set<String> = []
    private var firstIDs: Set<String> = []
    private var lastIDs: Set<String> = []
    private var bySong: [String: [KeptLine]] = [:]
    @ObservationIgnored private var lastSearch: (query: String, results: [FoundLine])?
    @ObservationIgnored private var lastDay: (calendar: Calendar, start: Date, line: KeptLine?)?
    private let file: URL
    /// It's there, and couldn't be read. Nothing is written over it until it has been.
    private var isUnread = false
    /// The one just played from its page, until the player has pointed it out.
    var arriving: KeptLine?
    /// How often that was asked for: the first time's wait doesn't end the second's.
    private var arrivals = 0

    init(file: URL = .applicationSupportDirectory.appending(path: "Kept Lines.json")) {
        self.file = file
        do {
            lines = try Self.read(file)
        } catch {
            lines = []
            isUnread = true
        }
        index()
    }

    private static func read(_ file: URL) throws -> [KeptLine] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        do {
            return try JSONDecoder().decode([KeptLine].self, from: data)
        } catch {
            // Out of the way of the next one kept, which would replace it.
            let name = file.deletingPathExtension()
            var aside = name.appendingPathExtension("unreadable.json")
            if FileManager.default.fileExists(atPath: aside.path) {
                aside = name.appendingPathExtension("unreadable \(UUID().uuidString).json")
            }
            try FileManager.default.moveItem(at: file, to: aside)
            return []
        }
    }

    /// Tries again to read what couldn't be before; throws if it still can't.
    func readIfNeeded() throws {
        guard isUnread else { return }
        lines = try Self.read(file)
        isUnread = false
    }

    /// Has the player point `line` out once its song is there. It may never get there.
    func expect(_ line: KeptLine) {
        arriving = line
        arrivals += 1
        Task { [arrivals] in
            try? await Task.sleep(for: .seconds(15))
            if arrivals == self.arrivals { arriving = nil }
        }
    }

    private func index() {
        lastSearch = nil
        lastDay = nil
        ids = Set(lines.flatMap { line in line.parts.map { KeptLine.id($0, trackURI: line.trackURI) } })
        firstIDs = Set(lines.compactMap { line in line.parts.first.map { KeptLine.id($0, trackURI: line.trackURI) } })
        lastIDs = Set(lines.compactMap { line in line.parts.last.map { KeptLine.id($0, trackURI: line.trackURI) } })
        bySong = Dictionary(grouping: lines, by: \.trackURI).mapValues { $0.sorted { ($0.time ?? 0) < ($1.time ?? 0) } }
    }

    /// The three most recent matches shown above Spotify's results.
    func search(_ query: String) -> [FoundLine] {
        let lines = self.lines // Stay subscribed to changes even on a cache hit.
        if let lastSearch, lastSearch.query == query { return lastSearch.results }
        guard let words = KeptLine.searchWords(query) else { return [] }
        var results: [FoundLine] = []
        for line in lines {
            if let ranges = line.ranges(of: words) {
                results.append(FoundLine(line: line, ranges: ranges))
                if results.count == 3 { break }
            }
        }
        lastSearch = (query, results)
        return results
    }

    func todaysLine(on day: Date = .now) -> KeptLine? {
        let lines = self.lines
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        if let lastDay, lastDay.calendar == calendar, lastDay.start == start { return lastDay.line }
        let line = TodaysLine.of(lines, on: day)
        lastDay = (calendar, start, line)
        return line
    }

    /// On its own, or as one of a few.
    func isKept(_ text: String, of track: Track) -> Bool {
        guard !ids.isEmpty else { return false }
        return ids.contains(KeptLine.id(text, trackURI: track.playURI))
    }

    /// Whether what was kept starts with this line.
    func isFirst(_ text: String, of track: Track) -> Bool {
        guard !firstIDs.isEmpty else { return false }
        return firstIDs.contains(KeptLine.id(text, trackURI: track.playURI))
    }

    /// Whether what was kept ends with this line.
    func isLast(_ text: String, of track: Track) -> Bool {
        guard !lastIDs.isEmpty else { return false }
        return lastIDs.contains(KeptLine.id(text, trackURI: track.playURI))
    }

    /// Where in a song its kept lines are, in milliseconds.
    func starts(in track: Track) -> [Int] {
        lines(of: track).filter { $0.time != nil }.map(\.startMs)
    }

    /// A song's kept lines, in the order they're sung.
    func lines(of track: Track) -> [KeptLine] { bySong[track.playURI] ?? [] }

    /// Throws when it couldn't be saved, and keeps nothing then. It takes the place of any of its lines
    /// that were kept before.
    func keep(_ line: KeptLine) throws {
        try readIfNeeded()
        try save([line] + lines.filter { $0.trackURI != line.trackURI || !line.contains($0) })
    }

    func remove(_ id: KeptLine.ID) throws {
        try readIfNeeded()
        try save(lines.filter { $0.id != id })
    }

    /// How many of what was kept this line is in.
    func count(with text: String, of track: Track) -> Int { lines(of: track).count { $0.parts.contains(text) } }

    /// Whatever this line is in.
    func removeAll(with text: String, of track: Track) throws {
        try readIfNeeded()
        try save(lines.filter { $0.trackURI != track.playURI || !$0.parts.contains(text) })
    }

    /// Undoes the last change: `lines` is what there was before it.
    func bringBack(_ lines: [KeptLine]) throws { try save(lines) }

    private func save(_ lines: [KeptLine]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(lines).write(to: file, options: .atomic)
        self.lines = lines
    }
}
