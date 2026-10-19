import Foundation
import OSLog

/// Remembers each song's lyrics, NetEase romanization and translations on disk, so a song
/// played again, or one prepared ahead from the Spotify queue, shows everything at once.
/// It lives in Caches, which iOS may empty when storage runs low; everything can be fetched again.
actor LyricsCache {
    static let shared = LyricsCache()

    struct Entry: Codable {
        var lines: [LyricLine]?
        /// NetEase's romanized lines; empty when NetEase has none, `nil` when not looked up yet.
        var netEase: [NetEaseLyricsService.RomanizedLine]?
        /// Translations by `LyricsTranslation.cacheKey`, each mapping a line's text to its translation.
        var translations: [String: [String: String]] = [:]
    }

    /// Roughly a few MB; the least recently played songs go first.
    private static let maxEntries = 500

    private let logger = Logger(subsystem: "lyrics.app", category: "Cache")
    private let directory = URL.cachesDirectory.appending(path: "Songs", directoryHint: .isDirectory)
    private var entries: [String: Entry] = [:]
    private var didPrune = false

    // MARK: Reading

    func lines(for trackID: String) -> [LyricLine]? {
        entry(for: trackID)?.lines
    }

    func netEase(for trackID: String) -> [NetEaseLyricsService.RomanizedLine]? {
        entry(for: trackID)?.netEase
    }

    func translations(for trackID: String, key: String) -> [String: String] {
        entry(for: trackID)?.translations[key] ?? [:]
    }

    // MARK: Writing

    func setLines(_ lines: [LyricLine], for trackID: String) {
        update(trackID) { $0.lines = lines }
    }

    func setNetEase(_ lines: [NetEaseLyricsService.RomanizedLine], for trackID: String) {
        update(trackID) { $0.netEase = lines }
    }

    func addTranslations(_ translations: [String: String], for trackID: String, key: String) {
        guard !translations.isEmpty else { return }
        update(trackID) { $0.translations[key, default: [:]].merge(translations) { _, new in new } }
    }

    // MARK: Storage

    private func entry(for trackID: String) -> Entry? {
        if let entry = entries[trackID] {
            return entry
        }
        guard
            let url = fileURL(for: trackID),
            let data = try? Data(contentsOf: url),
            let entry = try? JSONDecoder().decode(Entry.self, from: data)
        else {
            return nil
        }
        entries[trackID] = entry
        // Mark it recently used, so pruning keeps songs that are played often.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return entry
    }

    private func update(_ trackID: String, _ change: (inout Entry) -> Void) {
        guard let url = fileURL(for: trackID) else { return }
        var entry = self.entry(for: trackID) ?? Entry()
        change(&entry)
        entries[trackID] = entry
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
        } catch {
            logger.error("Couldn't save \(trackID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        pruneOnce()
    }

    /// Spotify ids are base62; anything else is refused rather than used as a file name.
    private func fileURL(for trackID: String) -> URL? {
        guard !trackID.isEmpty, trackID.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        return directory.appending(path: "\(trackID).json")
    }

    /// Once per launch, drops the least recently used songs beyond `maxEntries`.
    private func pruneOnce() {
        guard !didPrune else { return }
        didPrune = true
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        guard files.count > Self.maxEntries else { return }
        let byAge = files.sorted { lastUsed($0) < lastUsed($1) }
        for url in byAge.prefix(files.count - Self.maxEntries) {
            try? FileManager.default.removeItem(at: url)
        }
        entries.removeAll()
    }

    private func lastUsed(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
