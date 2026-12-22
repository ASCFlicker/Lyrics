#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Lyrics

/// Now Playing's pieces as they're clicked and dragged, in a window out of sight.
@MainActor
@Suite("Now Playing's pieces take their own touches", .serialized)
struct NowPlayingPiecesTests {
    @MainActor
    private final class Record {
        var events: [String] = []
    }

    // MARK: Drags on the title

    /// The song's title, which opens its album, with the drags it takes.
    private func title(_ record: Record, inLandscape: Bool) -> some View {
        Button { record.events.append("album") } label: {
            Text("A made-up title that goes on for a while").font(.system(size: 20, weight: .bold)).lineLimit(1)
        }
        .buttonStyle(.plain)
        .frame(width: 400, height: 120, alignment: .topLeading)
        .contentShape(.rect)
        .playerDrags(
            hide: DragGesture(minimumDistance: 20).onEnded { _ in record.events.append("hide") },
            takesHide: inLandscape,
            pull: DragGesture(minimumDistance: 12, coordinateSpace: .global).onEnded { _ in record.events.append("pull") },
            takesPull: !inLandscape
        )
    }

    @Test func swipingAcrossTheTitleHidesThePlayer() async {
        let record = Record()
        let window = await HostedWindow(size: CGSize(width: 400, height: 120)) { title(record, inLandscape: true) }
        defer { window.close() }
        // It starts and ends on the title.
        await window.drag(from: CGPoint(x: 250, y: 12), by: CGSize(width: -180, height: 2))
        #expect(record.events == ["hide"])
    }

    @Test func pullingOnTheTitlePullsThePlayerDown() async {
        let record = Record()
        let window = await HostedWindow(size: CGSize(width: 400, height: 120)) { title(record, inLandscape: false) }
        defer { window.close() }
        // Too short to leave the title, about 24 points tall.
        await window.drag(from: CGPoint(x: 100, y: 4), by: CGSize(width: 0, height: 16))
        #expect(record.events == ["pull"])
    }

    @Test(arguments: [true, false])
    func tappingTheTitleOpensTheAlbum(inLandscape: Bool) async {
        let record = Record()
        let window = await HostedWindow(size: CGSize(width: 400, height: 120)) { title(record, inLandscape: inLandscape) }
        defer { window.close() }
        await window.click(CGPoint(x: 100, y: 12))
        #expect(record.events == ["album"])
    }

    // MARK: The handle and the header

    private let phone = CGSize(width: 402, height: 874)
    private let statusBar: CGFloat = 59

    /// An iPhone's portrait player, its pieces declared with the handle last, to show that the
    /// order they're in doesn't matter.
    private func player(_ record: Record, enlarged: Bool = false) -> some View {
        let handleBottom = NowPlayingHandlePlacement.bottom(safeAreaTop: statusBar)
        return NowPlayingLayout(
            isLarge: false,
            artworkEnlarged: enlarged,
            playerHidden: false,
            handleBottom: handleBottom,
            isHalfOpen: false,
            safeArea: EdgeInsets(top: statusBar, leading: 0, bottom: 0, trailing: 0)
        ) {
            Button { record.events.append("art") } label: { Color.gray }
                .buttonStyle(.plain)
                .accessibilityLabel("Art")
                .nowPlayingPiece(.artwork)
            Button { record.events.append("album") } label: { Text("Title").frame(maxWidth: .infinity, minHeight: 45).contentShape(.rect) }
                .buttonStyle(.plain)
                .nowPlayingPiece(.title)
            Button { record.events.append("menu") } label: { Text("Aa").frame(width: 182, height: 54).contentShape(.rect) }
                .buttonStyle(.plain)
                .nowPlayingPiece(.buttons)
            Color.blue
                .nowPlayingPiece(.lyrics)
            NowPlayingHandle(safeAreaTop: statusBar) { record.events.append("close") }
                .nowPlayingPiece(.handle)
        }
        .safeAreaPadding(.top, statusBar)
    }

    @Test func theHeaderKeepsItsTapsUnderTheHandle() async {
        let record = Record()
        let window = await HostedWindow(size: phone) { player(record) }
        defer { window.close() }

        // The top of the buttons, inside the handle's touch area: 200 to 382 across, from 9 down.
        await window.click(CGPoint(x: 230, y: statusBar + 14))
        #expect(record.events == ["menu"])
        // And the top of the title, 90 to 192 across.
        record.events = []
        await window.click(CGPoint(x: 165, y: statusBar + 18))
        #expect(record.events == ["album"])
    }

    @Test func theHandleKeepsItsPlaceAndTheStatusBar() async {
        let record = Record()
        let window = await HostedWindow(size: phone) { player(record) }
        defer { window.close() }

        await window.click(CGPoint(x: phone.width / 2, y: statusBar + 3))
        #expect(record.events == ["close"])
        // The status bar above it takes the tap too.
        record.events = []
        await window.click(CGPoint(x: phone.width / 2, y: statusBar - 20))
        #expect(record.events == ["close"])
    }

    /// The enlarged art starts right under the handle, and leaves the handle its whole touch
    /// area, as there would be next to nothing of it otherwise.
    @Test func theHandleKeepsItsTouchAreaOverTheEnlargedArt() async {
        let record = Record()
        let window = await HostedWindow(size: phone) { player(record, enlarged: true) }
        defer { window.close() }

        await window.click(CGPoint(x: phone.width / 2, y: statusBar + 18))
        #expect(record.events == ["close"])
        record.events = []
        await window.click(CGPoint(x: phone.width / 2, y: statusBar + 60))
        #expect(record.events == ["art"])
    }

    @Test func voiceOverFindsTheHandleFirst() async {
        let record = Record()
        let window = await HostedWindow(size: phone, readsAccessibility: true) { player(record) }
        defer { window.close() }

        #expect(window.elements.first?.label == "Close Now Playing", "\(window.elements)")
        #expect(await window.press("Close Now Playing"))
        #expect(record.events == ["close"])
    }

    /// Turned on its side, an area behind the player takes swipes, and on a narrow screen it
    /// reaches as far as the handle, which is in front of it.
    @Test func theSwipeAreaDoesntCoverTheHandle() async {
        let record = Record()
        let size = CGSize(width: 594, height: 432)
        let window = await HostedWindow(size: size) {
            NowPlayingLayout(
                isLarge: false,
                artworkEnlarged: false,
                playerHidden: false,
                handleBottom: NowPlayingHandlePlacement.bottom(safeAreaTop: 0),
                isHalfOpen: false,
                safeArea: EdgeInsets()
            ) {
                NowPlayingHandle(safeAreaTop: 0) { record.events.append("close") }
                    .nowPlayingPiece(.handle)
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { record.events.append("area") }
                    .nowPlayingPiece(.playerArea)
                Color.gray
                    .nowPlayingPiece(.artwork)
                Color.gray.frame(minWidth: 288, minHeight: 170, maxHeight: 170)
                    .nowPlayingPiece(.controls)
            }
        }
        defer { window.close() }
        // Between the art and the lyrics, above the title.
        await window.click(CGPoint(x: 230, y: 120))
        #expect(record.events == ["area"])
        record.events = []
        await window.click(CGPoint(x: size.width / 2, y: 17))
        #expect(record.events == ["close"])
    }

    // MARK: Beside the Mac's sidebar

    /// A small window with the sidebar open: the heart and the title start after it.
    @Test(arguments: [360.0, 496.0])
    func controlsStayOutFromUnderTheSidebar(width: Double) async {
        let record = Record()
        let sidebar: CGFloat = 144
        let size = CGSize(width: width + sidebar, height: 800)
        let window = await HostedWindow(size: size) {
            HStack(spacing: 0) {
                Button { record.events.append("sidebar") } label: { Color.gray }
                    .buttonStyle(.plain)
                    .frame(width: sidebar)
                    .zIndex(1)
                NowPlayingLayout(
                    isLarge: false,
                    artworkEnlarged: false,
                    playerHidden: false,
                    isHalfOpen: false,
                    safeArea: EdgeInsets(top: 0, leading: sidebar, bottom: 0, trailing: 0),
                    coversScreen: false
                ) {
                    HStack {
                        Button { record.events.append("heart") } label: { Color.red.frame(width: 44, height: 44) }
                            .buttonStyle(.plain)
                        Spacer()
                        Button { record.events.append("queue") } label: { Color.red.frame(width: 44, height: 44) }
                            .buttonStyle(.plain)
                    }
                    .nowPlayingPiece(.controls)
                }
            }
        }
        defer { window.close() }

        let margin = PhonePortraitMetrics.playerMargin
        await window.click(CGPoint(x: sidebar + margin + 22, y: 770))
        await window.click(CGPoint(x: size.width - margin - 22, y: 770))
        #expect(record.events == ["heart", "queue"])
    }

    @Test func theWindowMakesRoomForWhatsInIt() {
        func smallest(_ content: some View) -> CGSize {
            NSHostingController(rootView: content.modifier(MinimumWindowContent())).sizeThatFits(in: .zero)
        }
        #expect(smallest(Color.clear) == CGSize(width: 360, height: 440))
        // Now Playing beside an open sidebar.
        let sidebar: CGFloat = 144
        let beside = smallest(Color.clear.frame(minWidth: sidebar + PhonePortraitMetrics.minimumWidth))
        #expect(beside == CGSize(width: 504, height: 440))
    }

    // MARK: The status card

    /// The lyrics' place beside the enlarged art on an iPhone in landscape: 48 points tall, or
    /// 24 under a title of two lines.
    @Test(arguments: [48.0, 24.0])
    func statusFitsALowPlace(height: Double) async throws {
        let record = Record()
        let window = await HostedWindow(size: CGSize(width: 391, height: 200), readsAccessibility: true) {
            VStack(spacing: 0) {
                LyricsStatusView(symbol: "text.quote", text: "No lyrics found", action: .init(title: "Try Again") {
                    record.events.append("again")
                })
                .frame(height: height)
                Button { record.events.append("title") } label: { Color.gray }
                    .buttonStyle(.plain)
            }
        }
        defer { window.close() }

        let button = try #require(window.elements.first { $0.label == "Try Again" }, "\(window.elements)")
        // It fits, but for the touch area, which reaches 8 points past what's drawn.
        #expect(button.frame.minY >= -8 && button.frame.maxY <= height + 8)
        #expect(await window.press("Try Again"))
        #expect(record.events == ["again"])
        // Nothing of it covers the title below.
        record.events = []
        await window.click(CGPoint(x: button.frame.midX, y: height + 12))
        #expect(record.events == ["title"])
    }

    @Test func statusKeepsItsCardWhereTheresRoom() async throws {
        let window = await HostedWindow(size: CGSize(width: 402, height: 300), readsAccessibility: true) {
            LyricsStatusView(symbol: "text.quote", text: "No lyrics found", action: .init(title: "Try Again") {})
        }
        defer { window.close() }
        let text = try #require(window.elements.first { $0.label == "No lyrics found" }, "\(window.elements)")
        let button = try #require(window.elements.first { $0.label == "Try Again" })
        // The button is under the text, and the card is centered.
        #expect(button.frame.minY >= text.frame.maxY)
        #expect(abs(text.frame.midX - 201) < 1)
    }
}
#endif
