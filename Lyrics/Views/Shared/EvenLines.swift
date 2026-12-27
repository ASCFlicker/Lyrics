import SwiftUI

/// Text broken into lines as usual, unless that leaves only a word or two on the last one: then its lines
/// are about as long as each other, on no more of them. A second text, hidden, has its words one under
/// another (`String.wordRows`), and no line gets too short for the longest.
struct EvenLines: Layout {
    /// How much of a line the last one takes to be left as it is.
    private static let enough: CGFloat = 0.45

    /// Its size for each width it has been offered.
    typealias Cache = [CGFloat: CGSize]

    func makeCache(subviews: Subviews) -> Cache { [:] }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = [:] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let text = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite, width > 0 else { return text.sizeThatFits(proposal) }
        if let size = cache[width] { return size }
        let size = Self.size(of: text, words: subviews.dropFirst().first, width: width)
        cache[width] = size
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        // The hidden one too, or it reaches out of here, and a list leaves room for that.
        for text in subviews { text.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }

    /// The hidden one's baseline is another where it's empty.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? {
        subviews.first.map { bounds.minY + $0.dimensions(in: ProposedViewSize(bounds.size))[guide] }
    }

    private static func size(of text: LayoutSubview, words: LayoutSubview?, width: CGFloat) -> CGSize {
        func size(_ width: CGFloat) -> CGSize { text.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        let line = text.sizeThatFits(.unspecified), usual = size(width)
        let lines = (usual.height / max(line.height, 1)).rounded()
        guard lines > 1, line.width - (lines - 1) * usual.width < enough * usual.width else { return usual }
        var narrow = max(line.width / lines, words?.sizeThatFits(.unspecified).width.rounded(.up) ?? 0), wide = usual.width
        while wide - narrow > 4 {
            let middle = (narrow + wide) / 2
            if size(middle).height > usual.height + 1 { narrow = middle } else { wide = middle }
        }
        return CGSize(width: wide.rounded(.up), height: usual.height)
    }
}
