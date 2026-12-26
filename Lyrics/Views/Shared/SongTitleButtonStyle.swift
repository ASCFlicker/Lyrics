import SwiftUI

/// Tactile press highlight for song titles that navigate when tapped.
struct SongTitleButtonStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var cornerRadius: CGFloat = 8
    var outset: EdgeInsets = EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        let highContrast = contrast == .increased
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.white.opacity(highContrast ? 0.28 : 0.18))
                    .overlay {
                        if highContrast {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(.white.opacity(0.55), lineWidth: 1)
                        }
                    }
                    .padding(EdgeInsets(
                        top: -outset.top,
                        leading: -outset.leading,
                        bottom: -outset.bottom,
                        trailing: -outset.trailing
                    ))
                    .opacity(isPressed ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isPressed)
    }
}
