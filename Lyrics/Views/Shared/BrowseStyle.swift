import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Blurred Now Playing cover (or a still fallback mesh) shared behind Library and browse screens.
struct BrowseBackdrop: View {
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @State private var size: CGSize = .zero
    @State private var prepared: Prepared?

    private struct Prepared {
        let source: ObjectIdentifier
        let sigma: Double
        let image: PlatformImage
    }

    private struct RenderKey: Equatable {
        let source: ObjectIdentifier?
        let sigma: Double?
    }

    /// Extra shade so secondary text (white at 0.65) stays at least 4.5:1 over bright covers
    /// (`0.32` gives `4.48:1`; `0.33` gives `4.54:1` for every brightness ≥ 0.35).
    static let extraShade: Double = 0.33

    var body: some View {
        let image = artwork?.image
        let source = image.map(ObjectIdentifier.init)
        let sigma = (size.width > 0 && size.height > 0)
            ? BrowseBackdropImage.sigma(for: image, in: size)
            : nil
        let matched = prepared.flatMap {
            $0.source == source && $0.sigma == sigma ? $0.image : nil
        }

        // Use the player's cover, holding the fallback mesh still while browsing.
        ArtworkBackdrop(image: image, brightness: artwork?.brightness, isShowing: false, blurredImage: matched)
            .overlay {
                // A little more shade behind the smaller secondary labels on bright covers.
                Color.black.opacity(image == nil ? 0 : Self.extraShade)
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.8), value: image)
            }
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            // Expand the measured backdrop past container and keyboard safe areas so sigma stays
            // matched to the full drawn cover and doesn't recompute when bars or the keyboard move.
            .ignoresSafeArea()
            .task(id: RenderKey(source: source, sigma: sigma)) {
                guard let image, let source, let sigma else {
                    prepared = nil
                    return
                }
                // Debounce only resize steps on the same cover; new covers render immediately.
                if let current = prepared, current.source == source, current.sigma != sigma {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                }
                let rendered = await BrowseBackdropImage.render(image, sigma: sigma)
                guard !Task.isCancelled, let rendered else { return }
                prepared = Prepared(source: source, sigma: sigma, image: rendered)
            }
            .accessibilityHidden(true)
    }
}

extension View {
    /// Applies the shared blurred artwork backdrop behind a full browse screen.
    func browseSurface() -> some View {
        background { BrowseBackdrop() }
    }

    /// Fades scrolling content out just above the mini player, so rows don't show between it and
    /// the tab bar. Apply it to the scroll view itself, before `browseSurface()` or
    /// `browseList()`, whose backdrop stays whole.
    func fadesAboveMiniPlayer() -> some View {
        modifier(MiniPlayerFade())
    }

    /// Plain list with a transparent scroll background over the shared browse backdrop.
    func browseList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .browseSurface()
    }

    /// Removes list row separators and row backgrounds for transparent rows with comfortable insets.
    func browseRow() -> some View {
        modifier(BrowseRowModifier())
    }
}

private struct MiniPlayerFade: ViewModifier {
    #if os(iOS)
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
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
        content.mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: isCovered ? PlayerStyle.inset : 0)
            }
            .padding(.bottom, miniPlayerHeight)
            // Content still reaches under the navigation bar and Duo's glass side controls.
            .ignoresSafeArea(edges: isCovered ? [.horizontal, .top] : .all)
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

private struct BrowseRowModifier: ViewModifier {
    func body(content: Content) -> some View {
        let horizontal = PlayerStyle.browseInset
        content
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: horizontal, bottom: 8, trailing: horizontal))
    }
}

extension EnvironmentValues {
    /// Short phone layouts leave little space between the toolbar and mini player.
    var compactBrowseHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }
}
