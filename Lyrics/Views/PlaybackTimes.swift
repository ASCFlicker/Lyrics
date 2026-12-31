import Combine
import CoreText
import SwiftUI

/// How much of the song has played, and how much is left.
///
/// On the Mac they're layers while the song just plays. For each new `Text`, SwiftUI goes over the views of the
/// whole window, twice a second as the two don't change together. It still draws them under a finger,
/// as it fades one time into another there.
struct PlaybackTimes: View {
    let clock: PlaybackClock
    let durationMs: Int
    let scrubbedMs: Int?
    /// The clock's position as the finger came down.
    let scrubStartMs: Int
    /// The white text's, except under a finger.
    let opacity: Double
    #if os(macOS)
    /// Nothing is left of the fade that ends a drag.
    @State private var hasSettled = true
    @Environment(\.dynamicTypeSize) private var type
    #endif

    static let font = Font.caption2.weight(.semibold).monospacedDigit()
    static let fade = Animation.easeOut(duration: 0.15)

    private var isScrubbing: Bool { scrubbedMs != nil }

    private var line: some View {
        Text(verbatim: "0:00").frame(maxWidth: .infinity).hidden()
    }

    var body: some View {
        // In front of a line that stays as it is, or the whole player would be laid out again each second.
        #if os(macOS)
        line
            .overlay {
                // The largest type can run out of room, which SwiftUI knows what to do about.
                if isScrubbing || !hasSettled || type.isAccessibilitySize {
                    text(startMs: type.isAccessibilitySize ? nil : scrubStartMs)
                        .transition(.identity)
                } else {
                    UnderBaseline {
                        line
                        PlaybackTimesLayers(clock: clock, durationMs: durationMs, opacity: opacity)
                            .allowsHitTesting(false)
                    }
                    .transition(.identity)
                }
            }
            .font(Self.font)
            .onChange(of: isScrubbing) { if isScrubbing { hasSettled = false } }
            .task(id: isScrubbing) {
                guard !isScrubbing, !hasSettled else { return }
                try? await Task.sleep(for: .seconds(0.25))
                if !Task.isCancelled { hasSettled = true }
            }
        #else
        line
            .overlay { text(startMs: nil) }
            .font(Self.font)
        #endif
    }

    private func text(startMs: Int?) -> some View {
        PlaybackTimesText(clock: clock, durationMs: durationMs, scrubbedMs: scrubbedMs, startMs: startMs, opacity: opacity)
    }
}

/// The times as SwiftUI draws them.
private struct PlaybackTimesText: View {
    let clock: PlaybackClock
    let durationMs: Int
    let scrubbedMs: Int?
    /// What it takes over from the layers with, to fade from.
    let startMs: Int?
    let opacity: Double
    @State private var playedMs: Int
    @State private var hasStarted: Bool

    init(clock: PlaybackClock, durationMs: Int, scrubbedMs: Int?, startMs: Int?, opacity: Double) {
        (self.clock, self.durationMs, self.scrubbedMs, self.startMs, self.opacity) = (clock, durationMs, scrubbedMs, startMs, opacity)
        _playedMs = State(initialValue: clock.progressMs)
        _hasStarted = State(initialValue: startMs == nil)
    }

    var body: some View {
        let seconds = PlaybackSeconds(ms: hasStarted ? scrubbedMs ?? playedMs : startMs ?? playedMs, durationMs: durationMs)
        HStack {
            Text(verbatim: seconds.playedText)
            Spacer()
            Text(verbatim: seconds.leftText)
        }
        .foregroundStyle(.white.opacity(hasStarted && scrubbedMs != nil ? 1 : opacity))
        .onAppear {
            // SwiftUI can only fade from what's been on screen, so it skips the frame that took.
            if !hasStarted { withAnimation(PlaybackTimes.fade.delay(-1.0 / 60)) { hasStarted = true } }
        }
        .followsSeconds(of: clock, durationMs: durationMs, in: $playedMs)
    }
}

#if os(macOS)
/// Puts the second view between the first one's baseline and its bottom, so its top edge is the line the
/// text stands on, and VoiceOver outlines no more or less than the text.
private struct UnderBaseline: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = ProposedViewSize(bounds.size)
        let baseline = subviews[0].dimensions(in: size)[VerticalAlignment.firstTextBaseline]
        subviews[0].place(at: bounds.origin, proposal: size)
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + baseline),
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height - baseline)
        )
    }
}

/// The times as layers, which follow the clock themselves.
private struct PlaybackTimesLayers {
    let clock: PlaybackClock
    let durationMs: Int
    let opacity: Double

    private func update(_ view: PlaybackTimesView, _ environment: EnvironmentValues) {
        let look = PlaybackTimesView.Look(
            font: PlaybackTimes.font.resolve(in: environment.fontResolutionContext).ctFont,
            opacity: opacity,
            isMirrored: environment.layoutDirection == .rightToLeft,
            scale: environment.displayScale
        )
        view.show(clock, durationMs: durationMs, look: look)
    }
}

extension PlaybackTimesLayers: NSViewRepresentable {
    func makeNSView(context: Context) -> PlaybackTimesView { PlaybackTimesView() }
    func updateNSView(_ view: PlaybackTimesView, context: Context) { update(view, context.environment) }
}

/// The text stands on its top edge, where SwiftUI has the baseline of its own.
final class PlaybackTimesView: NSView {
    struct Look: Equatable {
        var font: CTFont
        var opacity: Double
        var isMirrored: Bool
        var scale: CGFloat
    }

    let played = TimeLayer()
    let left = TimeLayer()
    private var clock: PlaybackClock?
    private var durationMs = 0
    private var look: Look?
    private var subscription: AnyCancellable?
    /// What the layers were last drawn for.
    private var shown: (seconds: PlaybackSeconds, look: Look, width: CGFloat)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(played)
        layer?.addSublayer(left)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // Read with the bar, as one position.
    override func isAccessibilityElement() -> Bool { false }
    override func layout() {
        super.layout()
        refresh()
    }

    func show(_ clock: PlaybackClock, durationMs: Int, look: Look) {
        self.durationMs = durationMs
        self.look = look
        if clock !== self.clock {
            self.clock = clock
            subscription = clock.objectWillChange.sink { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    private func refresh() {
        guard let clock, let look, bounds.width > 0 else { return }
        let seconds = PlaybackSeconds(ms: clock.progressMs, durationMs: durationMs)
        let isSame = shown.map { $0.look == look && $0.width == bounds.width } ?? false
        if isSame, shown?.seconds == seconds { return }
        let old = isSame ? shown?.seconds : nil
        shown = (seconds, look, bounds.width)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if old?.played != seconds.played {
            played.show(seconds.playedText, look, isOnRight: look.isMirrored, in: bounds.width)
        }
        if old?.left != seconds.left {
            left.show(seconds.leftText, look, isOnRight: !look.isMirrored, in: bounds.width)
        }
    }
}

/// One of the times, on the pixels where SwiftUI's `Text` has it.
final class TimeLayer: CALayer {
    private(set) var text = ""
    private var line: CTLine?
    private var origin = CGPoint.zero

    func show(_ text: String, _ look: PlaybackTimesView.Look, isOnRight: Bool, in width: CGFloat) {
        let color = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: look.opacity)
        let attributes = [kCTFontAttributeName: look.font, kCTForegroundColorAttributeName: color] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
        let line = CTLineCreateWithAttributedString(string)
        var (ascent, descent) = (CGFloat.zero, CGFloat.zero)
        let length = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        func toPixels(_ value: CGFloat, _ rule: FloatingPointRoundingRule) -> CGFloat {
            (value * look.scale).rounded(rule) / look.scale
        }
        let (over, under, room) = (ascent.rounded(.up), descent.rounded(.up), toPixels(length, .up))
        self.text = text
        self.line = line
        // The part of a pixel left over is behind the text.
        origin = CGPoint(x: look.isMirrored ? room - length : 0, y: under)
        contentsScale = look.scale
        frame = CGRect(
            x: isOnRight ? toPixels(width, .toNearestOrAwayFromZero) - room : 0,
            y: -over, width: room, height: over + under
        )
        setNeedsDisplay()
    }

    override func draw(in context: CGContext) {
        guard let line else { return }
        if contentsAreFlipped() {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
    }
}
#endif
