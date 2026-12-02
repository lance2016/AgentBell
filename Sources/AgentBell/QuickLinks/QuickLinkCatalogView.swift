import AppKit
import SwiftUI

struct QuickLinkCatalogView: View {
    private typealias Row = (entry: QuickLinkCatalog.Entry, url: URL)
    private typealias Section = (title: String, rows: [Row])

    let catalog: QuickLinkCatalog
    let open: (URL) -> Void
    let back: () -> Void

    @State private var environment = QuickLinkCatalog.Environment.test
    @State private var search = ""

    private var groups: [Section] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.groups.compactMap { group -> Section? in
            let rows = group.entries.compactMap { entry -> Row? in
                guard let url = entry.url(in: environment), entry.matches(query, url: url) else { return nil }
                return (entry, url)
            }
            return rows.isEmpty ? nil : (group.title, rows)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .frame(width: 25, height: 26)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .accessibilityLabel("返回快捷链接")
                .help("返回快捷链接")
                Text(catalog.title).font(.headline)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)

            VStack(spacing: 8) {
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
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if groups.isEmpty {
                Text("当前环境没有匹配的链接")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
                    .frame(height: 310, alignment: .top)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(groups, id: \.title) { section in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(section.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 2)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(section.rows, id: \.entry.id) { row in
                                    linkRow(row.entry, url: row.url)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)
                }
                .frame(height: 310)
            }

            if let url = catalog.portalURL {
                Divider()
                Button { open(url) } label: {
                    HStack {
                        Label("打开门户原页", systemImage: "globe")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .padding(4)
            }
        }
        .frame(width: 360)
    }

    private func linkRow(_ entry: QuickLinkCatalog.Entry, url: URL) -> some View {
        Button { open(url) } label: {
            HStack(spacing: 8) {
                Image(systemName: entry.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(entry.name)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: 29)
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
