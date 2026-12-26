import SwiftUI

/// The main action on a screen, such as Play: the system's prominent glass in the app's green,
/// with a black label, as white is too faint on that green.
struct GreenProminentButtonStyle: PrimitiveButtonStyle {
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
            label.foregroundStyle(isGreen ? Color.black : .white)
        }

        /// The system draws the glass dark gray instead while the button is disabled, and on
        /// the Mac while its window is in the background. Black wouldn't show on that.
        private var isGreen: Bool {
            #if os(macOS)
            isEnabled && appearsActive
            #else
            isEnabled
            #endif
        }
    }
}

extension PrimitiveButtonStyle where Self == GreenProminentButtonStyle {
    static var greenProminent: GreenProminentButtonStyle { GreenProminentButtonStyle() }
}
