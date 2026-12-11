enum TaskSplitLayout {
    static let defaultWidth = 260.0
    static let step = 24.0

    /// The widest the list may get: 420 in a small window, growing with a large one up
    /// to 560, so a maximised window can show long titles and counts whole.
    static func maxWidth(total: Double) -> Double {
        min(560, max(420, total * 0.35))
    }

    static func clamped(_ width: Double, total: Double) -> Double {
        min(max(width, 200), max(200, min(maxWidth(total: total), total - 370)))
    }

    static func adjusted(_ width: Double, by offset: Double, total: Double) -> Double {
        clamped(clamped(width, total: total) + offset, total: total)
    }
}
