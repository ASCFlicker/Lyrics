import AppKit
import SwiftUI

// Stand-ins for what the lyrics view touches outside its own files: no Spotify, Keychain, files or network.
typealias PlatformFont = NSFont

struct Track: Equatable { var playURI = "spotify:track:fixture" }
struct InstrumentalBreak: Equatable { let nextIndex: Int; let start: TimeInterval; let end: TimeInterval }
final class PlaybackClock: ObservableObject { @Published var progressMs = 0 }
final class PlayService: ObservableObject {
    static let shared = PlayService()
    @Published var errorMessage: String?
    @Published var confirmation: String?
}
struct Ink {
    static let paper = Ink(), night = Ink()
    var color: Color { .white }
    var ground: Ink { self }
}
@Observable final class NowPlayingArtwork { var ink: Ink? }
@MainActor @Observable final class CoverFlight {
    struct Place { struct Line { let text: String; let size: CGFloat; let style: Font.TextStyle; let weight: Font.Weight; let color: Color } }
    enum End { case player }
    var isMoving = false
    var isBringingQuote = false
    var quote: String?
}
struct Arriving { let trackURI: String; let parts: [String] }
@MainActor @Observable final class KeptLines {
    static let shared = KeptLines()
    var lines: [String] = []
    var arriving: Arriving?
    func isKept(_: String, of: Track) -> Bool { false }
    func isFirst(_: String, of: Track) -> Bool { false }
    func isLast(_: String, of: Track) -> Bool { false }
}
struct KeepsLine: ViewModifier {
    let line: LyricLine
    let track: Track?
    let hold: LyricHold
    /// Every row has one, so it counts the rows whose modifiers were built again.
    init(line: LyricLine, track: Track?, hold: LyricHold) {
        (self.line, self.track, self.hold) = (line, track, hold)
        Builds.count += 1
    }
    func body(content: Content) -> some View {
        content.contentShape(.rect).contextMenu { Button("Copy") {} }.accessibilityAction(named: "Keep") {}
    }
    static func keep(_: [LyricLine], of: Track, look: NowPlayingArtwork?) {}
    static func remove(_: LyricLine, of: Track) {}
}
enum BackdropShade { static func textOpacity(_ value: Double, increasedContrast: Bool) -> Double { value } }
struct TranslationShimmer: View { let font: Font; let seed: Int; var body: some View { Text(" ").font(font) } }
enum MiniPlayer { static let cornerRadius: CGFloat = 20 }
extension PrimitiveButtonStyle where Self == BorderlessButtonStyle { static var pressable: Self { .init() } }
extension EnvironmentValues { @Entry var isLargeLayout = false }
extension Animation { static let artworkResize = Animation.spring(response: 0.55, dampingFraction: 0.88) }
extension View {
    func lineFlightEnd(_: CoverFlight.End, _: CoverFlight.Place.Line?, in: CoordinateSpace, offset: CGSize) -> some View { self }
    func clearsWayForLine(_: Bool) -> some View { self }
    func followsLine(by _: Int) -> some View { self }
}
@MainActor enum Builds { static var count = 0 }
