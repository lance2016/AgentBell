import SwiftUI

/// Cards in as many columns as fit, each column stacking on its own: a tall card leaves no
/// hole beside it, as a grid's row does. Each card goes to the shortest column so far, so
/// the order still reads left to right, then down.
public struct CardColumns: Layout {
    var minColumnWidth: CGFloat
    var spacing: CGFloat

    public init(minColumnWidth: CGFloat = BellLayout.toolCardMinWidth, spacing: CGFloat = BellLayout.sectionGap) {
        self.minColumnWidth = minColumnWidth
        self.spacing = spacing
    }

    /// As many columns of at least `minColumnWidth` as fit, and never none.
    public static func columnCount(width: CGFloat, minColumnWidth: CGFloat, spacing: CGFloat) -> Int {
        max(1, Int((width + spacing) / (minColumnWidth + spacing)))
    }

    /// Where each card goes: its column, and its top within the stack.
    public static func arrange(heights: [CGFloat], columns: Int, spacing: CGFloat)
        -> (slots: [(column: Int, y: CGFloat)], height: CGFloat) {
        var tops = Array(repeating: CGFloat(0), count: max(1, columns))
        var slots: [(column: Int, y: CGFloat)] = []
        for height in heights {
            let column = tops.indices.min { tops[$0] < tops[$1] } ?? 0
            slots.append((column, tops[column]))
            tops[column] += height + spacing
        }
        let tallest = tops.max() ?? 0
        return (slots, heights.isEmpty ? 0 : tallest - spacing)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minColumnWidth
        return CGSize(width: width, height: layout(subviews, width: width).height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placement = layout(subviews, width: bounds.width)
        let proposal = ProposedViewSize(width: placement.columnWidth, height: nil)
        for (subview, slot) in zip(subviews, placement.slots) {
            let x = bounds.minX + CGFloat(slot.column) * (placement.columnWidth + spacing)
            subview.place(at: CGPoint(x: x, y: bounds.minY + slot.y), proposal: proposal)
        }
    }

    private func layout(_ subviews: Subviews, width: CGFloat)
        -> (slots: [(column: Int, y: CGFloat)], columnWidth: CGFloat, height: CGFloat) {
        let columns = Self.columnCount(width: width, minColumnWidth: minColumnWidth, spacing: spacing)
        let columnWidth = max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
        let arranged = Self.arrange(heights: heights, columns: columns, spacing: spacing)
        return (arranged.slots, columnWidth, arranged.height)
    }
}
