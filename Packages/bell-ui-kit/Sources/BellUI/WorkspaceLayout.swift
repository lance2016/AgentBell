import SwiftUI

/// Fits a page to the available pane, including when the sidebar is folded or resized.
/// Wider than the page's cap, the column keeps to the sidebar's side and the rest stays empty.
public struct WorkspacePage<Content: View>: View {
    var maxWidth: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    public init(maxWidth: CGFloat = BellLayout.workspaceWidth, @ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.maxWidth = maxWidth
        self.content = content
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, maxWidth)
            let contentWidth = max(0, width - 2 * BellLayout.inset)
            content(contentWidth)
                .frame(width: contentWidth)
                .padding(.horizontal, BellLayout.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

extension View {
    /// A capped column that starts at the pane's leading inset on every page, so its edge
    /// never moves when the page changes; a wide pane leaves its room on the trailing side.
    /// The header finds the same trailing edge with `BellLayout.trailingInset`.
    public func pageColumn(maxWidth: CGFloat = BellLayout.workspaceWidth) -> some View {
        frame(maxWidth: maxWidth - 2 * BellLayout.inset, alignment: .leading)
            .padding(.horizontal, BellLayout.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    public func workspaceColumn(maxWidth: CGFloat = BellLayout.workspaceWidth, top: CGFloat = BellLayout.inset) -> some View {
        pageColumn(maxWidth: maxWidth)
            .padding(.top, top)
            .padding(.bottom, BellLayout.inset)
    }

    /// An empty state alone on a scrolling page: as tall as the visible pane, less the
    /// column's insets, so it sits in the middle rather than at the top.
    public func fillsPane() -> some View {
        frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical) { height, _ in max(0, height - 2 * BellLayout.inset) }
    }

    /// Keep an empty message near the controls and centered across the content column.
    public func workspaceEmptyState() -> some View {
        frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
            .padding(.top, 36)
    }

    /// A grouped form kept to a readable width on the leading side of a wide pane.
    public func formColumn() -> some View {
        scrollContentBackground(.hidden)
            .frame(maxWidth: BellLayout.reportWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A heading shared by page sections and small tools. The symbol makes it easy
/// to scan across columns without introducing another status color.
public struct WorkspaceSectionTitle: View {
    let title: String
    var symbol: String?

    public init(title: String, symbol: String? = nil) {
        self.title = title
        self.symbol = symbol
    }

    public var body: some View {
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
    public func toolCard() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .modifier(SessionGroupSurface())
    }
}

/// Keeps page actions in view and wraps them below the leading controls when space is tight.
public struct WorkspaceToolbar<Leading: View, Trailing: View>: View {
    var horizontalInset: CGFloat
    /// Lines the bar up with a centred content column of this width, at the column's inset.
    var columnWidth: CGFloat?
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    public init(horizontalInset: CGFloat = 12, columnWidth: CGFloat? = nil,
                @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.horizontalInset = horizontalInset
        self.columnWidth = columnWidth
        self.leading = leading
        self.trailing = trailing
    }

    public var body: some View {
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
            .frame(minHeight: 28)
            .modifier(ToolbarColumn(horizontalInset: horizontalInset, columnWidth: columnWidth))
            .padding(.vertical, 10)
            CardDivider()
        }
    }
}

private struct ToolbarColumn: ViewModifier {
    let horizontalInset: CGFloat
    let columnWidth: CGFloat?

    public func body(content: Content) -> some View {
        if let columnWidth {
            content.pageColumn(maxWidth: columnWidth)
        } else {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, horizontalInset)
        }
    }
}

/// Compact scope row shared by tools, aligned with their content column.
public struct WorkspaceColumnScope<Content: View>: View {
    @ViewBuilder let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        VStack(spacing: 0) {
            content()
                .frame(minHeight: 34)
                .pageColumn()
            CardDivider()
        }
    }
}

/// Text is the primary cue; amber only reinforces production in either appearance.
public struct ToolEnvironmentBadge: View {
    let label: String
    var production: Bool

    public init(label: String, production: Bool = false) {
        self.label = label
        self.production = production
    }

    public var body: some View {
        HStack(spacing: 3) {
            if production {
                Image(systemName: "exclamationmark.triangle")
                    .accessibilityHidden(true)
            }
            Text(label)
        }
        .font(.rowMeta.weight(production ? .semibold : .regular))
        .foregroundStyle(production ? Color.amberText : Color.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background((production ? Color.amberText : Color.secondary).opacity(0.10), in: Capsule())
        .fixedSize()
    }
}

public enum ToolEnvironment {
    public static func isProduction(_ value: String) -> Bool {
        ["prod", "prd", "production", "online", "正式", "生产", "正式环境", "生产环境", "正式服", "生产服"].contains(
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }
}
