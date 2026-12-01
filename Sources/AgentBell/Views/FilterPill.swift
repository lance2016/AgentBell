import SwiftUI

/// One choice in a row of filters, such as 全部 4 or 出错 1: a quiet word and its count,
/// on a wash of the accent once picked, as Finder's search scope buttons. The same on
/// every page that filters a list.
struct FilterPill: View {
    let title: String
    let count: Int
    let picked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Text("\(count)").monospacedDigit()
            }
            .font(.system(size: 12, weight: picked ? .semibold : .regular))
            .foregroundStyle(picked ? Color.bellAccent : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(picked ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
        .accessibilityLabel("\(title) \(count)")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}
