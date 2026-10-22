import SwiftUI
#if os(macOS)
import AppKit

/// Album art as the platform decodes it.
typealias PlatformImage = NSImage
#else
import UIKit

/// Album art as the platform decodes it.
typealias PlatformImage = UIImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// Slowly drifting mesh gradient, used behind the login screen and when there is no artwork.
struct MeshBackdrop: View {
    var colors: [Color] = MeshBackdrop.night

    static let night: [Color] = [
        Color(red: 0.10, green: 0.07, blue: 0.22), Color(red: 0.20, green: 0.10, blue: 0.35), Color(red: 0.06, green: 0.10, blue: 0.24),
        Color(red: 0.12, green: 0.18, blue: 0.40), Color(red: 0.32, green: 0.16, blue: 0.45), Color(red: 0.08, green: 0.22, blue: 0.36),
        Color(red: 0.04, green: 0.05, blue: 0.12), Color(red: 0.10, green: 0.08, blue: 0.20), Color(red: 0.03, green: 0.06, blue: 0.14)
    ]

    static let spotify: [Color] = [
        Color(red: 0.02, green: 0.12, blue: 0.08), Color(red: 0.05, green: 0.30, blue: 0.16), Color(red: 0.03, green: 0.10, blue: 0.12),
        Color(red: 0.06, green: 0.22, blue: 0.20), Color(red: 0.11, green: 0.55, blue: 0.28), Color(red: 0.04, green: 0.20, blue: 0.24),
        Color(red: 0.01, green: 0.04, blue: 0.04), Color(red: 0.03, green: 0.12, blue: 0.08), Color(red: 0.01, green: 0.05, blue: 0.06)
    ]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Holds still with Reduce Motion on.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            MeshGradient(
                width: 3,
                height: 3,
                points: points(at: context.date.timeIntervalSinceReferenceDate),
                colors: colors
            )
        }
        .ignoresSafeArea()
    }

    private func points(at time: TimeInterval) -> [SIMD2<Float>] {
        let a = Float(sin(time * 0.35)) * 0.12
        let b = Float(cos(time * 0.27)) * 0.12
        return [
            [0, 0], [0.5 + b, 0], [1, 0],
            [0, 0.5 + a], [0.5 + b, 0.5 - a], [1, 0.5 - b],
            [0, 1], [0.5 - a, 1], [1, 1]
        ]
    }
}

/// Blurred album art behind Now Playing; falls back to the mesh when there is no artwork.
struct ArtworkBackdrop: View {
    let image: PlatformImage?

    var body: some View {
        ZStack {
            if let image {
                Color.clear
                    .overlay {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 60, opaque: true)
                            .saturation(1.4)
                            .scaleEffect(1.3)
                    }
                    .clipped()
                    .id(image)
                    .transition(.opacity)
            } else {
                MeshBackdrop()
                    .transition(.opacity)
            }

            // Keeps white lyrics legible on bright covers.
            LinearGradient(
                colors: [.black.opacity(0.25), .black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: image)
    }
}

/// Square album art with a soft shadow, or a placeholder note.
struct ArtworkView: View {
    let image: PlatformImage?
    var cornerRadius: CGFloat = 12

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.1))
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
    }
}

extension EnvironmentValues {
    #if os(macOS)
    /// A Mac window big enough for the iPad's arrangements, set by `NowPlayingView` from the
    /// window's size. Smaller windows get the iPhone's.
    @Entry var isLargeLayout = true
    #else
    /// Full-screen iPad: both size classes regular. iPhones (even Pro Max in landscape) and
    /// narrow iPad split views are compact in at least one direction and keep the phone layout.
    var isLargeLayout: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }
    #endif
}
