import SwiftUI

extension View {
    /// The system's glass for a button that isn't the main action, with a light label. On the Mac a tint from
    /// around it, such as the ink's or white, would fill the glass, which white and pale labels don't show on. On
    /// iOS that only colors the label.
    func clearGlassButton() -> some View {
        #if os(macOS)
        buttonStyle(.glass).tint(nil as Color?)
        #else
        buttonStyle(.glass)
        #endif
    }
}
