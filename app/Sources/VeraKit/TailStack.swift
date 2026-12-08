import SwiftUI

/// The last lines of a conversation in a card of fixed height: as many whole rows as the height holds, the newest at
/// the bottom, the older ones left out from the top (never a row cut in half, never spilling out of the card). Asked
/// for its ideal height it wants all of them; asked for the least, nothing — it gives rows up instead.
public struct TailStack: Layout {
    public var spacing: CGFloat

    public init(spacing: CGFloat = 5) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        if let h = proposal.height { return CGSize(width: width, height: h) }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.maxY
        var fits = true
        for view in subviews.reversed() {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if fits, y - size.height >= bounds.minY - 0.5 {
                y -= size.height
                view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
                y -= spacing
            } else {
                // Out of the card: placed far above with no size, so nothing of it shows.
                fits = false
                view.place(at: CGPoint(x: bounds.minX, y: bounds.minY - 100_000), proposal: .zero)
            }
        }
    }
}
