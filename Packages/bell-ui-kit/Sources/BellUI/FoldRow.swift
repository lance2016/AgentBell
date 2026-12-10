import SwiftUI

/// The switch under a settings list kept short: how many rows are folded away, or 收起.
/// UI_DESIGN.md §6: a list of unknown length shows a few rows and never stretches the page.
public struct FoldRow: View {
    /// Rows hidden while folded.
    let hidden: Int
    /// What is counted: 人, 个申请, 条.
    let unit: String
    @Binding var expanded: Bool

    public init(hidden: Int, unit: String, expanded: Binding<Bool>) {
        self.hidden = hidden
        self.unit = unit
        self._expanded = expanded
    }

    public var body: some View {
        Button(expanded ? "收起" : "还有 \(hidden) \(unit) · 显示全部") { expanded.toggle() }
            .buttonStyle(.link)
            .font(.rowDetail)
    }
}
