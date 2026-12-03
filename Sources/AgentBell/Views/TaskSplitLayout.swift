enum TaskSplitLayout {
    static let defaultWidth = 260.0
    static let step = 24.0

    static func clamped(_ width: Double, total: Double) -> Double {
        min(max(width, 200), max(200, min(420, total - 370)))
    }

    static func adjusted(_ width: Double, by offset: Double, total: Double) -> Double {
        clamped(clamped(width, total: total) + offset, total: total)
    }
}
