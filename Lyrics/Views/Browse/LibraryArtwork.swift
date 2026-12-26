import SwiftUI

/// Missing covers stay recognizable across launches, renames and sort changes.
/// Only the small, bounded Recently Played shelf draws the record grooves.
struct LibraryArtwork: View {
    let id: String
    var symbol: String?
    /// Sized for list thumbnails and tiles. A page's large cover passes its own.
    var symbolSize: CGFloat = 24

    private static let colors: [(Color, Color)] = [
        (Color(red: 0.98, green: 0.54, blue: 0.36), Color(red: 0.54, green: 0.10, blue: 0.29)),
        (Color(red: 0.38, green: 0.72, blue: 0.98), Color(red: 0.15, green: 0.18, blue: 0.59)),
        (Color(red: 0.99, green: 0.76, blue: 0.37), Color(red: 0.66, green: 0.26, blue: 0.16)),
        (Color(red: 0.66, green: 0.54, blue: 1.00), Color(red: 0.31, green: 0.15, blue: 0.60)),
        (Color(red: 0.26, green: 0.82, blue: 0.71), Color(red: 0.03, green: 0.28, blue: 0.39)),
        (Color(red: 0.98, green: 0.51, blue: 0.71), Color(red: 0.50, green: 0.17, blue: 0.45))
    ]

    var body: some View {
        let key = id.utf8.reduce(UInt(0)) { ($0 &* 31) &+ UInt($1) }
        let (light, dark) = Self.colors[Int(key % UInt(Self.colors.count))]
        LinearGradient(colors: [light, dark], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                if let symbol {
                    Color.black.opacity(0.18)
                    Image(systemName: symbol)
                        .font(.system(size: symbolSize, weight: .semibold))
                        .foregroundStyle(.white)
                } else {
                    record(label: light)
                }
            }
    }

    private func record(label: Color) -> some View {
        let vinyl = Color(white: 0.07)
        let highlight = Color(white: 0.25)
        return Circle()
            .fill(AngularGradient(
                colors: [vinyl, highlight, vinyl, vinyl, highlight, vinyl, vinyl],
                center: .center,
                angle: .degrees(-75)
            ))
            .overlay {
                ForEach(0..<8) { i in
                    Circle()
                        .stroke(.white.opacity(0.09), lineWidth: 0.6)
                        .scaleEffect(0.48 + CGFloat(i) * 0.065)
                }
                Circle().fill(label.gradient).scaleEffect(0.38)
                Circle().fill(vinyl).scaleEffect(0.055)
            }
            .scaleEffect(1.12)
            .visualEffect { view, proxy in
                view.offset(x: proxy.size.width * 0.19, y: proxy.size.height * 0.14)
            }
    }
}
