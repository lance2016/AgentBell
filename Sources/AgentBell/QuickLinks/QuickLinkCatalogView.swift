import AppKit
import SwiftUI

struct QuickLinkCatalogView: View {
    private typealias Row = (entry: QuickLinkCatalog.Entry, url: URL)
    private typealias Section = (title: String, isShared: Bool, rows: [Row])

    let catalog: QuickLinkCatalog
    let open: (URL) -> Void
    @Binding var environment: QuickLinkCatalog.Environment
    var embeddedWidth: CGFloat?

    @State private var search = ""
    private var stackedToolbar: Bool { (embeddedWidth ?? .infinity) < 510 }
    private var usesColumns: Bool { (embeddedWidth ?? .infinity) >= 370 }

    private var groups: [Section] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.groups.compactMap { group -> Section? in
            let rows = group.entries.compactMap { entry -> Row? in
                guard let url = entry.url(in: environment), entry.matches(query, url: url) else { return nil }
                return (entry, url)
            }
            let isShared = group.entries.allSatisfy { $0.urls.keys.allSatisfy { $0 == "general" } }
            return rows.isEmpty ? nil : (group.title, isShared, rows)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let toolbar = stackedToolbar ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            toolbar {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索服务、日志或域名", text: $search)
                        .textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(7)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))

                Picker("环境", selection: $environment) {
                    ForEach(QuickLinkCatalog.Environment.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: stackedToolbar ? nil : 266)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Group {
                let sections = groups
                if sections.isEmpty {
                    Text("当前环境没有匹配的链接")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView { linkColumns(sections) }
                        .id(environment)
                }
            }
            .frame(height: embeddedWidth == nil ? 264 : nil)
            .frame(maxHeight: embeddedWidth == nil ? nil : .infinity)

            if let url = catalog.portalURL {
                Divider()
                Button { open(url) } label: {
                    HStack(spacing: 6) {
                        Label("打开门户原页", systemImage: "globe")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10))
                            .accessibilityHidden(true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 27)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            }
        }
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
                        linkRow(row.entry, url: row.url)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func linkRow(_ entry: QuickLinkCatalog.Entry, url: URL) -> some View {
        Button { open(url) } label: {
            HStack(spacing: 8) {
                Image(systemName: entry.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(entry.name)
                    .lineLimit(stackedToolbar ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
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
        .accessibilityLabel(entry.urls["general"] == nil ? "\(entry.name)，\(environment.title)" : entry.name)
        .help(entry.description ?? entry.name)
        .contextMenu {
            Button("复制链接", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
    }
}
