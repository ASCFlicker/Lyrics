import Foundation
import OSLog

/// "Is this in my library?" and "save / remove it", for any Spotify URI (songs, albums,
/// podcasts, episodes, artists, playlists), through the generic `/me/library` calls. Answers
/// are cached, so the like button and save buttons don't ask Spotify again for something
/// they've just shown, and checks for many URIs are sent 40 at a time.
///
///     let saved = LibraryStore.shared.savedState(for: uri)   // cached; nil = not known yet
///     try await LibraryStore.shared.isSaved(uri)             // asks Spotify if not cached
///     try await LibraryStore.shared.toggleSaved(uri)         // returns the new state
///
/// Views can observe it: `savedStates` changes as answers come in, and `revision` goes up
/// after every save or removal (the library lists reload on it).
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    /// Known answers, by URI.
    @Published private(set) var savedStates: [String: Bool] = [:]
    /// Goes up after each successful save or removal.
    @Published private(set) var revision = 0

    /// How many answers to keep; the oldest go first.
    nonisolated static let cacheLimit = 500

    private let api: SpotifyAPI
    private let isDemo: Bool
    /// URIs in the order their answers arrived, for trimming the cache.
    private var cacheOrder: [String] = []
    /// Checks in flight, so asking twice for the same URI sends one request.
    private var pending: [String: Task<Void, Error>] = [:]
    /// Bumped on `clear()` so checks already in flight don't repopulate after sign-out.
    private var generation = 0
    /// Goes up for a URI each time `setSaved` changes it, so a check sent before the change
    /// doesn't overwrite it with the answer from before.
    private var writeStamps: [String: Int] = [:]
    /// How many saves or removals of each URI are on their way to Spotify.
    private var writesInFlight: [String: Int] = [:]
    private let logger = Logger(subsystem: "lyrics.app", category: "LibraryStore")

    init(api: SpotifyAPI = .shared, isDemo: Bool? = nil) {
        self.api = api
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
    }

    // MARK: Reading

    /// The cached answer, or `nil` when it isn't known yet. Call `refresh` or `isSaved` to ask.
    func savedState(for uri: String) -> Bool? {
        savedStates[uri]
    }

    /// A save or removal of `uri` is on its way to Spotify.
    func isChanging(_ uri: String) -> Bool {
        writesInFlight[uri, default: 0] > 0
    }

    /// Whether `uri` is in the library, asking Spotify if the answer isn't cached.
    func isSaved(_ uri: String) async throws -> Bool {
        try await refresh([uri])
        return savedStates[uri] ?? false
    }

    /// Asks Spotify about every URI in `uris` that isn't cached or already being asked about,
    /// 40 per request, and waits for all of them.
    func refresh(_ uris: [String]) async throws {
        var seen = Set<String>()
        let unique = uris.filter { seen.insert($0).inserted }
        let missing = unique.filter { savedStates[$0] == nil && pending[$0] == nil }

        if !missing.isEmpty {
            if isDemo {
                remember(missing, saved: false)
            } else {
                let generation = self.generation
                for chunk in missing.chunked(into: SpotifyAPI.libraryURIsPerRequest) {
                    let stamps = chunk.map { writeStamps[$0, default: 0] }
                    let task = Task { [api] in
                        let answers = try await api.libraryContains(chunk)
                        await MainActor.run {
                            guard generation == self.generation else { return }
                            // A save or removal made while this was on its way is newer.
                            let unchanged = zip(zip(chunk, stamps), answers)
                                .filter { self.writeStamps[$0.0.0, default: 0] == $0.0.1 }
                            self.remember(unchanged.map(\.0.0), answers: unchanged.map(\.1))
                        }
                    }
                    for uri in chunk { pending[uri] = task }
                    Task {
                        _ = try? await task.value
                        for uri in chunk where pending[uri] == task { pending[uri] = nil }
                    }
                }
            }
        }

        var tasks: [Task<Void, Error>] = []
        for uri in unique {
            if let task = pending[uri], !tasks.contains(task) { tasks.append(task) }
        }
        for task in tasks {
            try await task.value
        }
    }

    /// Records answers learned some other way, such as songs that came back from Liked Songs.
    func remember(_ uris: [String], saved: Bool) {
        remember(uris, answers: Array(repeating: saved, count: uris.count))
    }

    // MARK: Changing

    /// Saves `uri` if it isn't in the library and removes it if it is. Shows the new state
    /// straight away and puts it back if Spotify refuses. Returns the new state.
    @discardableResult
    func toggleSaved(_ uri: String) async throws -> Bool {
        let isSaved = try await isSaved(uri)
        try await setSaved(!isSaved, uris: [uri])
        return !isSaved
    }

    /// Saves or removes `uris`, 40 per request, showing the change straight away and putting
    /// back whatever Spotify refused.
    func setSaved(_ saved: Bool, uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        let previous = uris.map { savedStates[$0] }
        for uri in uris {
            writeStamps[uri, default: 0] += 1
            writesInFlight[uri, default: 0] += 1
        }
        defer {
            for uri in uris {
                let left = writesInFlight[uri, default: 1] - 1
                writesInFlight[uri] = left > 0 ? left : nil
            }
        }
        remember(uris, saved: saved)
        guard !isDemo else {
            revision += 1
            return
        }
        var done = 0
        do {
            for chunk in uris.chunked(into: SpotifyAPI.libraryURIsPerRequest) {
                if saved {
                    try await api.saveToLibrary(chunk)
                } else {
                    try await api.removeFromLibrary(chunk)
                }
                done += chunk.count
            }
            revision += 1
        } catch {
            logger.error("Library \(saved ? "save" : "remove", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            for (uri, state) in zip(uris, previous).dropFirst(done) {
                if let state {
                    savedStates[uri] = state
                } else {
                    savedStates[uri] = nil
                    cacheOrder.removeAll { $0 == uri }
                }
            }
            if done > 0 { revision += 1 }
            throw error
        }
    }

    /// Forgets every answer, as after signing out.
    func clear() {
        generation += 1
        for task in pending.values { task.cancel() }
        pending = [:]
        savedStates = [:]
        cacheOrder = []
        writeStamps = [:]
    }

    // MARK: Cache

    private func remember(_ uris: [String], answers: [Bool]) {
        guard !uris.isEmpty else { return }
        var states = savedStates
        for (uri, answer) in zip(uris, answers) {
            if states.updateValue(answer, forKey: uri) == nil {
                cacheOrder.append(uri)
            }
        }
        if cacheOrder.count > Self.cacheLimit {
            let overflow = cacheOrder.count - Self.cacheLimit
            for uri in cacheOrder.prefix(overflow) { states[uri] = nil }
            cacheOrder.removeFirst(overflow)
        }
        savedStates = states
    }
}

private extension Array {
    /// Consecutive slices of at most `size` elements.
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: Swift.max(1, size)).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
