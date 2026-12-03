import SwiftUI

/// Fits a page to the available pane, including when the sidebar is folded or resized.
struct WorkspacePage<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, BellLayout.workspaceWidth)
            let contentWidth = max(0, width - 2 * BellLayout.inset)
            content(contentWidth)
                .frame(width: contentWidth)
                .padding(.horizontal, BellLayout.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

extension View {
    func workspaceColumn(maxWidth: CGFloat = BellLayout.workspaceWidth, top: CGFloat = BellLayout.inset) -> some View {
        frame(maxWidth: maxWidth - 2 * BellLayout.inset, alignment: .leading)
            .padding(.horizontal, BellLayout.inset)
            .padding(.top, top)
            .padding(.bottom, BellLayout.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A heading shared by page sections and small tools. The symbol makes it easy
/// to scan across columns without introducing another status color.
struct WorkspaceSectionTitle: View {
    let title: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.groupName)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func toolCard() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .modifier(SessionGroupSurface())
    }
}

/// Keeps page actions in view and wraps them below the leading controls when space is tight.
struct WorkspaceToolbar<Leading: View, Trailing: View>: View {
    var horizontalInset: CGFloat = 12
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    leading()
                    Spacer(minLength: 8)
                    trailing()
                }
                VStack(alignment: .leading, spacing: 8) {
                    leading()
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        trailing()
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 10)
            CardDivider()
        }
    }
}

