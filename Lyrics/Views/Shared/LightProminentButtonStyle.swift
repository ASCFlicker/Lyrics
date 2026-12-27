import SwiftUI

/// The main action on a screen, such as Play: the system's prominent glass in a light tint, a
/// page's ink or Spotify's green, with a black label, as white is too faint on either.
struct LightProminentButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            ProminentLabel(label: configuration.label)
        }
        .buttonStyle(.glassProminent)
    }

    private struct ProminentLabel<Label: View>: View {
        let label: Label

        @Environment(\.isEnabled) private var isEnabled
        #if os(macOS)
        @Environment(\.appearsActive) private var appearsActive
        #endif

        var body: some View {
            label.foregroundStyle(isTinted ? Color.black : .white)
        }

        /// The system draws the glass dark gray instead while the button is disabled, and on
        /// the Mac while its window is in the background. Black wouldn't show on that.
        private var isTinted: Bool {
            #if os(macOS)
            isEnabled && appearsActive
            #else
            isEnabled
            #endif
        }
    }
}

extension PrimitiveButtonStyle where Self == LightProminentButtonStyle {
    static var lightProminent: LightProminentButtonStyle { LightProminentButtonStyle() }
}
