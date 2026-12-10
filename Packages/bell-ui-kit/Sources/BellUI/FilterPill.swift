import SwiftUI

/// One choice in a row of filters, such as 全部 4 or 出错 1: a quiet word and its count,
/// on a grey step once picked, as Finder's search scope buttons, so the accent stays for
/// the selected row. The same on every page that filters a list. One weight picked or
/// not, so picking one never shifts its neighbours.
public struct FilterPill: View {
    let title: String
    let count: Int
    let picked: Bool
    let action: () -> Void

    public init(title: String, count: Int, picked: Bool, action: @escaping () -> Void) {
        self.title = title
        self.count = count
        self.picked = picked
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Text("\(count)").monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(picked ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(picked ? BellLayout.controlFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
        .accessibilityLabel("\(title) \(count)")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}
