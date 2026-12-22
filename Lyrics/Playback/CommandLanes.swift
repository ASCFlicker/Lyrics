import Foundation

/// Keeps playback commands of one kind in order. Spotify doesn't promise to apply requests in the
/// order they're sent, so while a command is on its way, the next of its kind waits for it, and
/// only the newest does: after dragging the volume to 20 and then 30, 20 is never sent if 10 is
/// still on its way. Kinds don't wait for each other, so a stalled volume request doesn't hold
/// up Pause.
@MainActor
final class CommandLanes {
    enum Lane: Hashable {
        case playPause, seek, shuffle, repeatMode, volume
    }

    private struct Waiting {
        let command: @MainActor () async -> Void
        let dropped: @MainActor () -> Void
    }

    private var busy: Set<Lane> = []
    private var waiting: [Lane: Waiting] = [:]

    /// Whether a command run in `lane` now would wait.
    func isBusy(_ lane: Lane) -> Bool { busy.contains(lane) }

    /// Runs `command` now, or once the one on its way in `lane` ends. If it's still waiting when a
    /// newer one takes its place or `dropWaiting` is called, it never runs, and `dropped` does
    /// instead.
    func run(
        in lane: Lane,
        dropped: @escaping @MainActor () -> Void = {},
        _ command: @escaping @MainActor () async -> Void
    ) {
        guard !busy.contains(lane) else {
            waiting.updateValue(Waiting(command: command, dropped: dropped), forKey: lane)?.dropped()
            return
        }
        busy.insert(lane)
        Task {
            await command()
            while let next = waiting.removeValue(forKey: lane) {
                await next.command()
            }
            busy.remove(lane)
        }
    }

    /// Drops the commands still waiting in `lanes`: a seek once the song is skipped, say.
    func dropWaiting(in lanes: Set<Lane>) {
        for lane in lanes {
            waiting.removeValue(forKey: lane)?.dropped()
        }
    }

    /// Drops everything still waiting, as after logging out.
    func dropAllWaiting() {
        dropWaiting(in: Set(waiting.keys))
    }
}
