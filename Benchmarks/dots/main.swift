struct Driven: View {
    @ObservedObject var clock: PlaybackClock
    var body: some View {
        InstrumentalDots(instrumentalBreak: .init(nextIndex: 0, start: 0, end: 600), clock: clock, isPlaying: true, isLarge: true)
            .frame(width: 420, height: 80)
            .background(.black)
    }
}

@MainActor
final class Frames: ObservableObject {
    static let shared = Frames()
    @Published var date = Date()
}

struct DrivenDate { let date: Date }

/// Stands in for a revision's TimelineView off screen, where none ticks.
struct DrivenTimeline<Content: View>: View {
    @ObservedObject private var frames = Frames.shared
    @ViewBuilder let content: (DrivenDate) -> Content
    var body: some View { content(DrivenDate(date: frames.date)) }
}

@MainActor
func run() {
    let seconds = 20, playback = PlaybackClock()
    let host = NSHostingView(rootView: Driven(clock: playback))
    host.frame.size = CGSize(width: 420, height: 80)
    let isShown = CommandLine.arguments.contains("window")
    var window: NSWindow?
    if isShown {
        NSApplication.shared.setActivationPolicy(.accessory)
        window = NSWindow(contentRect: host.frame, styleMask: .titled, backing: .buffered, defer: false)
        window?.contentView = host
        window?.center()
        window?.orderFrontRegardless()
        RunLoop.main.run(until: Date() + 2)
    }
    func settle() {
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date())
    }
    settle()
    let start = clock()
    if isShown {
        for tick in 1...(seconds * 5) {
            playback.update(tick * 200)
            RunLoop.main.run(until: Date() + 0.2)
        }
    } else {
        for frame in 1...(seconds * 60) {
            if frame % 12 == 0 { playback.update(frame / 12 * 200) }
            Frames.shared.date += 1.0 / 60
            settle()
        }
    }
    let cpu = Double(clock() - start) / Double(CLOCKS_PER_SEC)
    print(isShown ? "window" : "driven", String(format: "%.2f ms CPU per second of a break", cpu / Double(seconds) * 1000))
    withExtendedLifetime(window) {}
}
MainActor.assumeIsolated { run() }
