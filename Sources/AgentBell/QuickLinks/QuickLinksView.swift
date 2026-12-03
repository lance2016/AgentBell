import AppKit
import SwiftUI

struct QuickLinksButton: View {
    let project: String?
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: "link")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityLabel("快捷链接")
        .help("快捷链接")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            let links = QuickLinksWindow.shared
            QuickLinksLauncher(store: links.store, catalog: links.catalog, project: project, open: open) { link in
                showing = false
                links.edit(link, project: project)
            }
        }
    }

    private func open(_ url: URL) {
        showing = false
        NSWorkspace.shared.open(url)
    }
}

struct QuickLinksLauncher: View {
    static let catalogWidth: CGFloat = 620
    static let personalWidth: CGFloat = 360

    let store: QuickLinkStore
    let catalog: QuickLinkCatalog?
    let project: String?
    let open: (URL) -> Void
    let edit: (QuickLink?) -> Void
    let embeddedWidth: CGFloat?

    @State private var showingPersonalLinks: Bool
    @State private var environment = QuickLinkCatalog.Environment.test

    init(
        store: QuickLinkStore, catalog: QuickLinkCatalog?, project: String?,
        open: @escaping (URL) -> Void, startInPersonalLinks: Bool = false,
        embeddedWidth: CGFloat? = nil, edit: @escaping (QuickLink?) -> Void
    ) {
        self.store = store
        self.catalog = catalog
        self.project = project
        self.open = open
        self.edit = edit
        self.embeddedWidth = embeddedWidth
        _showingPersonalLinks = State(initialValue: startInPersonalLinks)
    }

    var body: some View {
        if let catalog {
            // The source stays put on the bar while the actions beside it follow it.
            VStack(alignment: .leading, spacing: 0) {
                if showingPersonalLinks {
                    personalLinks(showTitle: false, leading: AnyView(sourcePicker(catalog)))
                } else {
                    QuickLinksBar { sourcePicker(catalog) } trailing: { EmptyView() }
                    QuickLinkCatalogView(catalog: catalog, open: open, environment: $environment,
                                         embeddedWidth: embeddedWidth)
                }
            }
            .frame(width: embeddedWidth ?? Self.catalogWidth)
        } else {
            personalLinks(showTitle: embeddedWidth == nil)
                .frame(width: embeddedWidth ?? Self.personalWidth)
        }
    }

    private func sourcePicker(_ catalog: QuickLinkCatalog) -> some View {
        Picker("链接来源", selection: $showingPersonalLinks) {
            Text(catalog.title).tag(false)
            Text("我的链接").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private func personalLinks(showTitle: Bool, leading: AnyView? = nil) -> some View {
        QuickLinksView(store: store, project: project, open: open, edit: edit,
                       showTitle: showTitle, embedded: embeddedWidth != nil, leading: leading)
    }
}

/// The launcher's top bar: what is shown on the leading side, its actions on the trailing
/// side. Too narrow for both, the actions move to a line of their own and keep their names.
private struct QuickLinksBar<Leading: View, Trailing: View>: View {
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
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
        }
    }
}

struct QuickLinksPage: View {
    private struct EditRequest: Identifiable {
        let id = UUID()
        let link: QuickLink?
    }

    let project: String?
    @State private var editing: EditRequest?

    var body: some View {
        let links = QuickLinksWindow.shared
        GeometryReader { geometry in
            QuickLinksLauncher(
                store: links.store, catalog: links.catalog, project: project,
                open: { NSWorkspace.shared.open($0) }, embeddedWidth: min(geometry.size.width, 760)
            ) { link in
                editing = EditRequest(link: link)
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .sheet(item: $editing) { request in
            QuickLinkEditor(store: links.store, existing: request.link, project: project) {
                editing = nil
            }
            .frame(width: 460, height: 455)
        }
    }
}

struct QuickLinkIcon: View {
    let link: QuickLink
    var size: CGFloat = 16

    var body: some View {
        Group {
            if link.icon != .symbol, let data = link.iconData, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: link.icon == .symbol ? link.symbol : "link")
                    .font(.system(size: size * 0.8, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct QuickLinksView: View {
    let store: QuickLinkStore
    let project: String?
    let open: (URL) -> Void
    let edit: (QuickLink?) -> Void
    var showTitle = true
    var embedded = false
    /// What leads the bar, such as the switch between the catalog and these links.
    var leading: AnyView?
    @State private var managing = false

    private var sections: [(title: String, links: [QuickLink])] {
        var sections = [(String, [QuickLink])]()
        if let project {
            sections.append(((project as NSString).lastPathComponent, store.links.filter { $0.project == project }))
        }
        sections.append(("通用", store.links.filter { $0.project == nil }))
        return sections.filter { !$0.1.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuickLinksBar {
                leading
                if showTitle { Text("快捷链接").font(.headline) }
            } trailing: {
                TemplateTransferMenu(filename: "AgentBell 快捷链接", visibleItems: sections.flatMap(\.links)) {
                    try store.importArchive($0, project: project)
                }
                if !sections.isEmpty {
                    Button(managing ? "完成" : "管理") { managing.toggle() }
                        .buttonStyle(.borderless)
                        .help(managing ? "结束编辑" : "点一条链接来编辑它")
                }
                // On the page the way to add sits with the other actions, as on 常用命令.
                if embedded {
                    Button { edit(nil) } label: {
                        Label("添加链接…", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let error = store.error {
                InlineError(error)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }

            if sections.isEmpty {
                if embedded {
                    ContentUnavailableView {
                        Label("还没有自己的链接", systemImage: "link")
                    } description: {
                        Text("把常用的网站和服务加进来，一个链接可以分环境各填一个地址。")
                    } actions: {
                        Button("添加链接…") { edit(nil) }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    Text("还没有快捷链接")
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            } else if embedded {
                ScrollView { linkList.padding(.top, 8) }
            } else {
                ViewThatFits(in: .vertical) {
                    linkList
                    ScrollView { linkList }
                }
                .padding(.top, 8)
                .frame(maxHeight: 320)
            }

            if !embedded {
                Divider()
                Button { edit(nil) } label: {
                    Label("添加链接…", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .padding(4)
            }
        }
        .frame(maxHeight: embedded ? .infinity : nil, alignment: .top)
    }

    private var linkList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sections.indices, id: \.self) { index in
                let section = sections[index]
                VStack(alignment: .leading, spacing: 2) {
                    Text(section.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.links) { link in
                        row(link)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func row(_ link: QuickLink) -> some View {
        if managing {
            rowButton(link, symbol: "pencil") { edit(link) }
                .accessibilityLabel("编辑\(link.name)")
        } else if link.usesEnvironmentButtons {
            HStack(spacing: 8) {
                QuickLinkIcon(link: link)
                Text(link.name).lineLimit(1).help(link.name)
                Spacer(minLength: 6)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { environmentButtons(link) }.fixedSize()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 4)], spacing: 4) {
                        environmentButtons(link)
                    }
                    .frame(width: 176)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .contextMenu { Button("编辑…") { edit(link) } }
        } else if let url = link.destinations.first?.url {
            rowButton(link, symbol: "arrow.up.right") { open(url) }
                .help(url.absoluteString)
                .contextMenu { Button("编辑…") { edit(link) } }
        }
    }

    private func rowButton(_ link: QuickLink, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                QuickLinkIcon(link: link)
                Text(link.name).lineLimit(1)
                Spacer()
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
    }

    private func environmentButtons(_ link: QuickLink) -> some View {
        ForEach(link.destinations) { destination in
            if let url = destination.url {
                Button { open(url) } label: {
                    Text(destination.label)
                        .lineLimit(1)
                        .font(.caption)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("\(link.name)，\(destination.label)")
                .help("\(destination.label) · \(url.absoluteString)")
            }
        }
    }
}
