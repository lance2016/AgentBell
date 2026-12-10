import AppKit
import BellUI
import SwiftUI

struct QuickLinkCatalogView: View {
    private typealias Row = (entry: QuickLinkCatalog.Entry, destination: QuickLinkCatalog.Destination)
    private typealias Section = (title: String, isShared: Bool, rows: [Row])

    let catalog: QuickLinkCatalog
    let open: (URL) -> Void
    @Binding var environment: QuickLinkCatalog.Environment
    var embeddedWidth: CGFloat?
    var searchFocusRequest = 0
    /// In the window the list takes the height left; the popover keeps a fixed one.
    var fillsHeight = false

    @State private var search = ""
    @FocusState private var searchFocused: Bool
    private var stackedToolbar: Bool { (embeddedWidth ?? .infinity) < 510 }
    private var usesColumns: Bool { (embeddedWidth ?? .infinity) >= 370 }
    private var fixedListHeight: CGFloat? { embeddedWidth == nil && !fillsHeight ? 264 : nil }

    private var groups: [Section] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.groups.compactMap { group -> Section? in
            let rows: [Row] = group.entries.compactMap { entry -> Row? in
                guard let destination = entry.destination(in: environment),
                      entry.matches(query, url: destination.url) else { return nil }
                return (entry: entry, destination: destination)
            }
            let isShared = rows.allSatisfy { $0.destination.environment == nil }
            return rows.isEmpty ? nil : (title: group.title, isShared: isShared, rows: rows)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let toolbar = stackedToolbar ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            toolbar {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("搜索服务、日志或域名", text: $search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onChange(of: searchFocusRequest) { _, _ in searchFocused = true }
                    if !search.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") {
                            search = ""
                            searchFocused = true
                        }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(7)
                .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
                .frame(maxWidth: stackedToolbar || embeddedWidth == nil ? .infinity : 420)

                Picker("环境", selection: $environment) {
                    ForEach(QuickLinkCatalog.Environment.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: stackedToolbar ? nil : 244)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, embeddedWidth == nil ? 12 : 0)
            .padding(.vertical, 10)

            Group {
                let sections = groups
                if sections.isEmpty {
                    ContentUnavailableView("没有匹配的链接", systemImage: "magnifyingglass")
                        .workspaceEmptyState()
                } else {
                    ScrollView {
                        if embeddedWidth != nil {
                            catalogGroups(sections)
                        } else {
                            linkColumns(sections)
                        }
                    }
                    .id(environment)
                }
            }
            .frame(height: fixedListHeight)
            .frame(maxHeight: fixedListHeight == nil ? .infinity : nil)

            if embeddedWidth == nil {
                CardDivider()
                CatalogPortalButton(url: catalog.portalURL, open: open)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
            }
        }
    }

    private func catalogGroups(_ sections: [Section]) -> some View {
        let columns = [GridItem(.adaptive(minimum: BellLayout.toolCardMinWidth), spacing: BellLayout.sectionGap,
                                alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: BellLayout.sectionGap) {
            ForEach(sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 6) {
                    WorkspaceSectionTitle(title: section.title)
                    ForEach(section.rows, id: \.entry.id) { row in
                        linkRow(row.entry, destination: row.destination)
                    }
                }
                .toolCard()
            }
        }
        .padding(.top, 4)
        .padding(.bottom, BellLayout.inset)
    }

    private func linkColumns(_ sections: [Section]) -> some View {
        let shared = sections.filter(\.isShared)
        let scoped = sections.filter { !$0.isShared }
        return HStack(alignment: .top, spacing: 12) {
            if usesColumns {
                if !scoped.isEmpty { column(scoped) }
                if !shared.isEmpty { column(shared) }
            } else {
                column(sections)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func column(_ sections: [Section]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 1) {
                    Text(section.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 3)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.rows, id: \.entry.id) { row in
                        linkRow(row.entry, destination: row.destination)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func linkRow(_ entry: QuickLinkCatalog.Entry, destination: QuickLinkCatalog.Destination) -> some View {
        let url = destination.url
        let badge = destination.environment?.title ?? "不分环境"
        return CopyLinkRow(url: url) {
            Button { open(url) } label: {
                HStack(spacing: 8) {
                    Image(systemName: entry.symbol)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(entry.name)
                        .lineLimit(embeddedWidth != nil || stackedToolbar ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    ToolEnvironmentBadge(label: badge, production: destination.environment == .prod)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 29)
                .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .accessibilityLabel("\(entry.name)，\(badge)")
            .help("\(badge) · \(entry.description ?? entry.name)")
        }
    }
}

/// A link row with a copy button that shows on hover, and a check for a moment after
/// copying. The context menu and VoiceOver reach the same copy.
private struct CopyLinkRow<Row: View>: View {
    let url: URL
    @ViewBuilder let row: () -> Row

    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 2) {
            row()
            if hovering || copied {
                Button(action: copy) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .foregroundStyle(.secondary)
                .help(copied ? "已复制" : "复制链接")
                .accessibilityLabel(copied ? "已复制" : "复制链接")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu { Button("复制链接", systemImage: "doc.on.doc", action: copy) }
        .accessibilityAction(named: "复制链接", copy)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}

struct CatalogPortalButton: View {
    let url: URL?
    let open: (URL) -> Void

    var body: some View {
        if let url {
            Button { open(url) } label: {
                Label("打开门户原页", systemImage: "arrow.up.right")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: BellLayout.controlHeight)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .fixedSize()
        }
    }
}
