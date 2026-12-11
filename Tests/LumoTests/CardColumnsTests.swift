import BellUI
import CoreGraphics
import Testing

struct CardColumnsTests {
    @Test func fitsAsManyColumnsAsTheMinimumWidthAllows() {
        // The page column at 1200 less the insets: three cards of 360 and two gaps of 12.
        #expect(CardColumns.columnCount(width: 1168, minColumnWidth: 360, spacing: 12) == 3)
        #expect(CardColumns.columnCount(width: 731, minColumnWidth: 360, spacing: 12) == 1)
        #expect(CardColumns.columnCount(width: 732, minColumnWidth: 360, spacing: 12) == 2)
        // Narrower than one card still gets a column.
        #expect(CardColumns.columnCount(width: 200, minColumnWidth: 360, spacing: 12) == 1)
    }

    @Test func eachCardGoesUnderTheShortestColumn() {
        // A tall first card: the next two fill the other column instead of leaving a hole.
        let arranged = CardColumns.arrange(heights: [300, 100, 100, 50], columns: 2, spacing: 10)
        #expect(arranged.slots.map(\.column) == [0, 1, 1, 1])
        #expect(arranged.slots.map(\.y) == [0, 0, 110, 220])
        #expect(arranged.height == 300)
    }

    @Test func noCardsTakeNoHeight() {
        #expect(CardColumns.arrange(heights: [], columns: 3, spacing: 12).height == 0)
        #expect(CardColumns.arrange(heights: [40], columns: 3, spacing: 12).height == 40)
    }
}
