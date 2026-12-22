import SwiftUI

extension View {
    /// Makes a list row act when tapped, and be a button to VoiceOver. A tap rather than a
    /// `Button`: a `Button` also fires when a sideways swipe lets go inside the row, so swiping
    /// a podcast as one does a song would play it. Give the row its accessibility element and
    /// label first.
    func rowTap(perform action: @escaping () -> Void) -> some View {
        contentShape(.rect)
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}
