import SwiftUI
#if os(iOS)
import UIKit
#endif

/// What a page is on: one flat color, its cover's or, without one, nearly black. The moving light is
/// the player's, where it says that the music is on.
struct BrowseBackdrop: View {
    @Environment(\.ground) private var ground

    var body: some View {
        ground
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

extension View {
    /// Puts the page's color behind a full browse screen.
    func browseSurface() -> some View {
        background { BrowseBackdrop() }
    }

    /// Fades scrolling content out just above the mini player, so rows don't show between it and
    /// the tab bar, or above the keyboard in Search. Apply it to the scroll view itself, before `browseSurface()` or
    /// `browseList()`, whose backdrop stays whole.
    func fadesAboveMiniPlayer() -> some View {
        modifier(MiniPlayerFade())
    }

    /// Lets scrolling content go out of sight under the page's bar while the title is there, so it
    /// doesn't show through it. `depth` is how far below the bar it's all there, and
    /// `fade` how long it takes, from above the bar if it's more. Apply it to the scroll
    /// view itself, as `fadesAboveMiniPlayer()`.
    func hidesUnderBar(_ hides: Bool, depth: CGFloat = 14, fade: CGFloat? = nil) -> some View {
        #if os(iOS)
        let fade = fade ?? min(depth, 22)
        return mask {
            ZStack {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: max(0, depth - fade))
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: fade)
                    Color.black
                }
                // From above the safe area, where nothing is over it.
                .padding(.top, min(depth - fade, 0))
                .ignoresSafeArea(edges: [.horizontal, .bottom])
                Color.black
                    .opacity(hides ? 0 : 1)
                    .ignoresSafeArea()
                    .animation(.easeOut(duration: 0.15), value: hides)
            }
        }
        #else
        // The Mac's lists already end below its toolbar.
        return self
        #endif
    }

    /// Fades a part of the page as a whole as it scrolls up to `top` (global), so that its last bits
    /// aren't left at the edge of the screen, or blurred behind the page's title: a line of text by the
    /// time it would be cut into, a cover as it goes under. Nil keeps it. `lead` is how far below that a line
    /// starts to; it's gone 10 points further up.
    func fadesOffTop(from top: CGFloat?, lead: CGFloat = 12) -> some View {
        visualEffect { content, geo in
            let frame = geo.frame(in: .global)
            let isText = frame.height < 100
            let start: CGFloat = isText ? lead : 0, way: CGFloat = isText ? 10 : frame.height * 0.45
            return content.opacity(top.map { min(max(1 - ($0 + start - frame.minY) / max(way, 1), 0), 1) } ?? 1)
        }
    }

    /// A page's cover gets smaller as it's scrolled up, from the bar down, and is gone before the title
    /// gets there, rather than being cut in two. Nil keeps it.
    func shrinksOffTop(from top: CGFloat?, anchor: UnitPoint) -> some View {
        visualEffect { content, geo in
            let frame = geo.frame(in: .global)
            // From where it is before the page is scrolled.
            let hidden = top.map { min(max(($0 + 12 - frame.minY) / max(frame.height, 1), 0), 1) } ?? 0
            let fade = min(max((hidden - 0.25) / 0.35, 0), 1)
            return content
                .scaleEffect(max(1 - hidden, 0.2), anchor: anchor)
                .opacity(1 - fade * fade * (3 - 2 * fade))
        }
    }

    /// Has a row that scrolls sideways end where it starts, fading in its margin, when there's something else
    /// to its left. On the right it goes on under what an iPhone Duo has down the side. False keeps it.
    func fadesOffStart(_ fades: Bool, margin: CGFloat) -> some View {
        mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [fades ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                    // As far as the highlight around the first one.
                    .frame(width: max(margin - 6, 0))
                Color.black
            }
            .padding(.leading, fades ? 0 : -400)
            .padding(.trailing, -400)
            // For the shadows.
            .padding(.vertical, -40)
        }
    }

    /// Fades a name out before it would go under the buttons down the side of an iPhone Duo. Covers do go
    /// under them.
    func clearsSideBar() -> some View { modifier(ClearsSideBar()) }

    /// Fades content out around the clock at the top of an open iPhone Duo's side bar, which a name
    /// scrolling by would run into. Covers still go under the buttons below it.
    func staysClearOfClock(_ clears: Bool) -> some View {
        mask {
            GeometryReader { geo in
                Color.black
                    .overlay(alignment: .topTrailing) {
                        Rectangle()
                            .frame(width: geo.safeAreaInsets.trailing + 8, height: 140)
                            .blur(radius: 10)
                            .opacity(clears ? 1 : 0)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .ignoresSafeArea()
            }
            .animation(.easeOut(duration: 0.15), value: clears)
        }
    }

    /// Plain list with a transparent scroll background over the shared browse backdrop.
    func browseList() -> some View {
        clearList()
            .browseSurface()
    }

    /// `browseList()` for a list whose page draws the backdrop (`CollectionPage`).
    func clearList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
    }

    /// Removes list row separators and row backgrounds for transparent rows with comfortable insets.
    /// `isRuled` draws a thin line under a song, from where its title starts.
    func browseRow(vertical: CGFloat = 8, isRuled: Bool = false) -> some View {
        modifier(BrowseRowModifier(vertical: vertical, isRuled: isRuled))
    }
}

/// The way to the rest of a section, at the end of its heading.
struct SeeAllLabel: View {
    /// The rest shows in place, and does now; nil where it has a page of its own.
    var isOpen: Bool? = nil

    var body: some View {
        HStack(spacing: 5) {
            Text(isOpen.map { $0 ? "Show Less" : "Show More" } ?? "See All")
            Image(systemName: isOpen == nil ? "chevron.forward" : "chevron.down")
                .font(.footnote.weight(.semibold))
                .rotationEffect(.degrees(isOpen == true ? 180 : 0))
        }
        .font(PlayerStyle.subtitle.weight(.semibold))
        .foregroundStyle(.white.opacity(0.8))
    }
}

private struct ClearsSideBar: ViewModifier {
    @Environment(\.sideBarX) private var edge

    func body(content: Content) -> some View {
        content.visualEffect { [edge] content, geo in
            content.opacity(edge.map { min(max(1 - (geo.frame(in: .global).maxX - $0) / 16, 0), 1) } ?? 1)
        }
    }
}

private struct MiniPlayerFade: ViewModifier {
    #if os(iOS)
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.isSearching) private var isSearching
    /// Where the scroll view's safe area ends (global).
    @State private var bottom: CGFloat = 0
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        // Mac lists already scroll clear of the player and toolbar but draw beneath both.
        // Keep the mask inside those insets. Leave room to scroll past the fade at the end.
        content
            .safeAreaPadding(.bottom, PlayerStyle.inset)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 8)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: PlayerStyle.inset)
                }
            }
        #else
        // Without a mini player nothing is hidden, and content runs to the screen's edge.
        let isCovered = miniPlayerHeight > 0
        let fades = isCovered || isSearching
        content.mask {
            VStack(spacing: 0) {
                Color.black
                // Gone just before the mini player, which would cut a line in two.
                LinearGradient(colors: [.black, .black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: fades ? PlayerStyle.inset : 0)
            }
            .padding(.bottom, miniPlayerHeight + (isCovered ? 5 : 0))
            // Content still reaches under the navigation bar and Duo's glass side controls.
            .ignoresSafeArea(edges: fades ? [.horizontal, .top] : .all)
        }
        // A mask doesn't stop touches: beside the tab bar, a tap would play a song nobody can see.
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).maxY }) { bottom = $0 }
        .gesture(HiddenRowsGate(top: isCovered ? bottom - miniPlayerHeight : .infinity))
        #endif
    }
}

#if os(iOS)
/// Takes every touch that starts below `top` (global) before the rows can, but lets it scroll.
/// A view over the rows would stop the scrolling too. The tab bar and mini player lie above
/// the scroll view, so their touches never get here.
private struct HiddenRowsGate: UIGestureRecognizerRepresentable {
    let top: CGFloat

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        // From the first touch, so rows get no tap, long press or swipe.
        recognizer.minimumPressDuration = 0
        recognizer.delegate = context.coordinator
        context.coordinator.top = top
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        context.coordinator.top = top
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var top: CGFloat = .infinity

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touch.location(in: nil).y >= top
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            Self.moves(other)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            !Self.moves(other)
        }

        /// Whether it scrolls, or pans something around the list such as the swipe back. A
        /// list's other pans are its rows' swipe actions.
        private static func moves(_ other: UIGestureRecognizer) -> Bool {
            if let scrollView = other.view as? UIScrollView {
                return other === scrollView.panGestureRecognizer
            }
            return other is UIPanGestureRecognizer
        }
    }
}
#endif

extension View {
    /// The line that `browseRow(isRuled:)` has under a song, for songs that aren't in a list: `gap` apart.
    func ruled(_ isRuled: Bool, gap: CGFloat) -> some View {
        modifier(RuledRow(isRuled: isRuled, gap: gap))
    }
}

private struct RuledRow: ViewModifier {
    let isRuled: Bool
    let gap: CGFloat
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if isRuled {
                PlayerStyle.rowRule(contrast)
                    .frame(height: 1 / scale)
                    // From the title on, which is under the cover in large text.
                    .padding(.leading, type.isAccessibilitySize ? 0 : PlayerStyle.rowArtworkSide + PlayerStyle.artworkGap)
                    .offset(y: gap / 2)
            }
        }
    }
}

private struct BrowseRowModifier: ViewModifier {
    let vertical: CGFloat
    let isRuled: Bool
    @Environment(\.browseInset) private var horizontal
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            .listRowSeparator(.hidden, edges: isRuled ? .top : .all)
            .listRowSeparatorTint(PlayerStyle.rowRule(contrast), edges: .bottom)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal))
    }
}

extension EnvironmentValues {
    /// From the screen's edges to what's on a page. See `PlayerStyle.browseInset(screenWidth:)`.
    @Entry var browseInset = PlayerStyle.browseInset(screenWidth: .infinity)

    /// Where the buttons down the side of an iPhone Duo start (global); nil without them.
    @Entry var sideBarX: CGFloat?

    /// Short phone layouts leave little space between the toolbar and mini player.
    var compactBrowseHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }
}
