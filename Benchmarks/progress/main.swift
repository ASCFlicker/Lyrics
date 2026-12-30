// run.sh inserts the production bar and its animation inside the same geometry reader.
private struct Full: View {
    @ObservedObject var clock: PlaybackClock
    let durationMs: Int

    var body: some View {
        let shownFraction = Double(clock.progressMs) / Double(durationMs)
        let scrubFraction: Double? = nil
        let onSeek: (() -> Void)? = {}
        GeometryReader { geo in
            // PRODUCTION_BAR
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let clockSource = PlaybackClock()
let mini = CommandLine.arguments.contains("mini")
let width: CGFloat = CommandLine.arguments.contains("wide") ? 1000 : 320
let duration = width == 320 ? 240_000 : 60_000
let window = NSPanel(contentRect: NSRect(x: 40, y: 40, width: width, height: 24),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.ignoresMouseEvents = true
window.alphaValue = 0.05
window.level = .floating
clockSource.update(duration / 4)
window.contentView = NSHostingView(rootView: Group {
    if mini {
        MiniPlayerProgress(clock: clockSource, durationMs: duration)
    } else {
        Full(clock: clockSource, durationMs: duration)
    }
}.frame(width: width, height: 24))
window.hidesOnDeactivate = false
window.center()
DispatchQueue.main.async { window.orderFrontRegardless() }

// Count main run-loop cycles as a cross-check on CPU time. These aren't frame counts.
var cycles = 0
let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
    cycles += 1
}
CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
var tick = 0
var start: UInt64 = 0
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    tick += 1
    if tick == 5 {
        cycles = 0
        start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    }
    if tick == 25 {
        let cpu = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e6
        print(mini ? "mini" : "full", width, "scale", window.backingScaleFactor,
              "occluded", !window.occlusionState.contains(.visible),
              "cycles", cycles, "CPU ms / 20 ticks", cpu)
        exit(0)
    }
    clockSource.update(clockSource.progressMs + 200)
}
app.run()
