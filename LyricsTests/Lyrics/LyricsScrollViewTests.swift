#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Lyrics

/// Lyrics on screen, as Now Playing lays them out.
@MainActor
private final class Stage: ObservableObject {
    @Published var size: CGSize
    @Published var current: Range<Int>
    @Published var isPlaying = true
    let lines: [LyricLine]
    let clock = PlaybackClock()

    init(size: CGSize, at line: Int, lines: [LyricLine]) {
        self.size = size
        current = line..<(line + 1)
        self.lines = lines
    }
}

private struct StageView: View {
    @ObservedObject var stage: Stage

    var body: some View {
        LyricsScrollView(lines: stage.lines, current: stage.current, clock: stage.clock, onSelect: { _ in }, isPlaying: stage.isPlaying)
            .frame(width: stage.size.width, height: stage.size.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.black)
    }
}

/// Runs the real view in a window and looks at the picture of it, as the view can't be asked where
/// it scrolled to. SwiftUI only animates in a window that counts as visible, so with the screen
/// locked these pass without checking.
@MainActor
@Suite("Lyrics scrolling through a resize", .serialized)
struct LyricsScrollViewTests {
    private static let portrait = CGSize(width: 360, height: 480)
    private static let landscape = CGSize(width: 700, height: 300)

    /// A window with `stage`, clear and on top of the others so it's neither in the way nor covered;
    /// nil when it can't be visible.
    private func window(showing stage: Stage) async throws -> NSWindow? {
        let window = NSWindow(
            contentRect: CGRect(x: 40, y: 40, width: Self.landscape.width, height: Self.portrait.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StageView(stage: stage))
        window.alphaValue = 0
        window.level = .floating
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        // For the lyrics to come to rest at the sung line.
        try await Task.sleep(for: .seconds(1))
        guard window.occlusionState.contains(.visible) else {
            window.orderOut(nil)
            return nil
        }
        return window
    }

    /// How bright each point of the lyrics is, row by row from the top.
    private func picture(of stage: Stage, in window: NSWindow) throws -> [[UInt8]] {
        let view = try #require(window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = try #require(rep.cgImage)
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (0..<Int(stage.size.height)).map { row in
            Array(pixels[(row * width)..<(row * width + Int(stage.size.width))])
        }
    }

    private func resize(_ stage: Stage, to size: CGSize, animation: Animation?) async throws {
        withAnimation(animation) { stage.size = size }
        // The second scroll back comes 1.2 s after the resize.
        try await Task.sleep(for: .seconds(2))
    }

    /// The sung line used to end up well off its place, or off screen, until the next one started.
    @Test(arguments: [nil, Animation.easeInOut(duration: 0.35), .artworkResize])
    func theSungLineGoesBackToItsPlace(animation: Animation?) async throws {
        let words = "every rooftop holds a secret of its own and nobody has come to ask".split(separator: " ")
        let lines = (0..<60).map { index in
            // Lines of all lengths, which wrap differently at each width.
            LyricLine(id: index, time: TimeInterval(index * 3), text: words.prefix(2 + (index * 7 + index * index) % 12).joined(separator: " "))
        }
        // It depended on where in the song and on timing, so several places at once.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for line in [14, 20, 25, 33, 41, 50] {
                let stage = Stage(size: Self.portrait, at: line, lines: lines)
                group.addTask { try await self.checkSungLine(of: stage, resizedWith: animation) }
            }
            try await group.waitForAll()
        }
    }

    private func checkSungLine(of stage: Stage, resizedWith animation: Animation?) async throws {
        guard let window = try await window(showing: stage) else { return }
        defer { window.orderOut(nil) }
        for size in [Self.landscape, Self.portrait] {
            try await resize(stage, to: size, animation: animation)
            // Only the sung line is fully white.
            let rows = try picture(of: stage, in: window).enumerated()
                .filter { $0.element.contains { $0 > 240 } }
                .map { CGFloat($0.offset) }
            guard let top = rows.first, let bottom = rows.last else {
                Issue.record("Line \(stage.current.lowerBound) isn't on screen at \(size)")
                continue
            }
            // The point 30% of the way down the line sits 30% of the way down the view, or 37% where it's low.
            let share = size.height < 440 ? 0.37 : 0.3
            let offset = top + (bottom - top) * share - size.height * share
            #expect(abs(offset) < 15, "Line \(stage.current.lowerBound) at \(size)")
        }
    }

    /// Opened partway through a song, the view used to scroll to the song's start, as it still
    /// counted the first lines as on screen. It also stays put as a window's edge is dragged.
    @Test func theLineBeingReadStaysThroughResizes() async throws {
        // Every line but those around line 40 is a solid bar, easy to tell from words.
        let lines = (0..<80).map { index in
            LyricLine(id: index, time: TimeInterval(index * 3), text: (39..<56).contains(index) ? "Porch light \(index)" : String(repeating: "█", count: 24))
        }
        let stage = Stage(size: Self.portrait, at: 40, lines: lines)
        stage.isPlaying = false
        guard let window = try await window(showing: stage) else { return }
        defer { window.orderOut(nil) }
        try await scroll(in: window, by: 240)
        #expect(try !showsBar(stage, in: window))

        try await resize(stage, to: Self.landscape, animation: nil)
        #expect(try !showsBar(stage, in: window))
        try await resize(stage, to: Self.portrait, animation: nil)
        #expect(try !showsBar(stage, in: window))

        // The window's edge dragged in, a little at a time.
        for step in 1...20 {
            stage.size.width = Self.portrait.width + CGFloat(step) * 10
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .seconds(1))
        #expect(try !showsBar(stage, in: window))
    }

    private func showsBar(_ stage: Stage, in window: NSWindow) throws -> Bool {
        try picture(of: stage, in: window).contains { row in
            // A row through words is mostly the black between and inside the letters.
            var longest = 0, run = 0
            for pixel in row {
                run = pixel > 60 ? run + 1 : 0
                longest = max(longest, run)
            }
            return longest > 100
        }
    }

    /// Scrolls the lyrics down with two fingers, as on a trackpad, which starts reading.
    private func scroll(in window: NSWindow, by points: Int32) async throws {
        let scrollView = try #require(window.contentView.flatMap(firstScrollView))
        func send(_ delta: Int32, phase: Int64) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -delta, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        // Began, changed and ended, as `CGScrollPhase` numbers them.
        try send(0, phase: 1)
        for _ in 0..<10 {
            try send(points / 10, phase: 2)
            try await Task.sleep(for: .milliseconds(16))
        }
        try send(0, phase: 4)
        try await Task.sleep(for: .milliseconds(300))
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap(firstScrollView).first
    }
}
#endif
