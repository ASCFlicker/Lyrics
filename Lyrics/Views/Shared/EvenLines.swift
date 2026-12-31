import SwiftUI

/// Text broken into lines as usual, unless that leaves only a word or two on the last one: then its lines
/// are about as long as each other, on no more of them. A second text, hidden, has its words one under
/// another (`String.wordRows`), and no line gets too short for the longest.
struct EvenLines: Layout {
    /// How much of a line the last one takes to be left as it is.
    private static let enough: CGFloat = 0.45

    /// Identifies the text and font metrics that produced `Cache.sizes`. When `nil`, any `updateCache`
    /// clears the cache (the safe default for callers whose inputs may change outside the layout value).
    struct CacheKey: Hashable, Sendable {
        let text: String
        let size: CGFloat
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?
        let displayScale: CGFloat
        let locale: Locale
        let layoutDirection: LayoutDirection
    }

    var cacheKey: CacheKey? = nil

    /// Its size for each width it has been offered, tied to `cacheKey` when provided.
    struct Cache {
        var key: CacheKey?
        var sizes: [CGFloat: CGSize] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache(key: cacheKey) }
    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        if cacheKey == nil || cache.key != cacheKey {
            cache = Cache(key: cacheKey)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let text = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite, width > 0 else { return text.sizeThatFits(proposal) }
        if let size = cache.sizes[width] { return size }
        let known = cacheKey.flatMap { Known.shared.size(of: $0, in: width) }
        let size = known ?? Self.size(of: text, words: subviews.dropFirst().first, width: width)
        if known == nil, let cacheKey { Known.shared.note(size, of: cacheKey, in: width) }
        // A window resize can propose hundreds of widths to every row.
        if cache.sizes.count >= 8 { cache.sizes.removeAll(keepingCapacity: true) }
        cache.sizes[width] = size
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        // The hidden one too, or it reaches out of here, and a list leaves room for that. With no room of its own
        // it isn't broken into lines again.
        for words in subviews.dropFirst() { words.place(at: bounds.origin, proposal: .zero) }
    }

    /// The sizes found for the lines with a `cacheKey`, as each is laid out twice on the Mac: in the list, and in
    /// the layer it's drawn in.
    final class Known: @unchecked Sendable {
        static let shared = Known()
        static let limit = 1000
        private struct Place: Hashable { let line: CacheKey, width: CGFloat }
        private let lock = NSLock()
        private var sizes: [Place: CGSize] = [:]

        var count: Int { lock.withLock { sizes.count } }

        func size(of line: CacheKey, in width: CGFloat) -> CGSize? {
            lock.withLock { sizes[Place(line: line, width: width)] }
        }

        func note(_ size: CGSize, of line: CacheKey, in width: CGFloat) {
            lock.withLock {
                if sizes.count >= Self.limit { sizes.removeAll(keepingCapacity: true) }
                sizes[Place(line: line, width: width)] = size
            }
        }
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
