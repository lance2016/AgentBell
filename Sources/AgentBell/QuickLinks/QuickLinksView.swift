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
    let searchFocusRequest: Int
    /// In a window of its own it grows with the window, from the popover's size.
    let resizable: Bool
    /// Told whether the team catalog is the source shown, which no project scope narrows.
    let showsCatalogChanged: (Bool) -> Void

    @State private var showingPersonalLinks: Bool
    /// Kept across openings: people mostly work in one environment at a time.
    @AppStorage("quickLinks.environment") private var environment = QuickLinkCatalog.Environment.test

    init(
        store: QuickLinkStore, catalog: QuickLinkCatalog?, project: String?,
        open: @escaping (URL) -> Void, startInPersonalLinks: Bool = false,
        embeddedWidth: CGFloat? = nil, searchFocusRequest: Int = 0, resizable: Bool = false,
        showsCatalogChanged: @escaping (Bool) -> Void = { _ in }, edit: @escaping (QuickLink?) -> Void
    ) {
        self.showsCatalogChanged = showsCatalogChanged
        self.store = store
        self.catalog = catalog
        self.project = project
        self.open = open
        self.edit = edit
        self.embeddedWidth = embeddedWidth
        self.searchFocusRequest = searchFocusRequest
        self.resizable = resizable
        _showingPersonalLinks = State(initialValue: startInPersonalLinks)
    }

    var body: some View {
        sources
            .onChange(of: showingPersonalLinks, initial: true) { _, personal in
                showsCatalogChanged(catalog != nil && !personal)
            }
    }

    @ViewBuilder private var sources: some View {
        if let catalog {
            // The source stays put on the bar while the actions beside it follow it.
            VStack(alignment: .leading, spacing: 0) {
                if showingPersonalLinks {
                    personalLinks(showTitle: false, leading: AnyView(sourcePicker(catalog)))
                } else {
                    WorkspaceToolbar(horizontalInset: embeddedWidth == nil ? 12 : 0) {
                        sourcePicker(catalog)
                    } trailing: {
                        if embeddedWidth != nil {
                            CatalogPortalButton(url: catalog.portalURL, open: open)
                        }
                    }
                    QuickLinkCatalogView(catalog: catalog, open: open, environment: $environment,
                                         embeddedWidth: embeddedWidth, searchFocusRequest: searchFocusRequest,
                                         fillsHeight: resizable)
                }
            }
            .modifier(LauncherFrame(width: embeddedWidth ?? Self.catalogWidth, resizable: resizable))
        } else {
            personalLinks(showTitle: embeddedWidth == nil)
                .modifier(LauncherFrame(width: embeddedWidth ?? Self.personalWidth, resizable: resizable,
                                        growsTaller: false))
        }
    }

    private func sourcePicker(_ catalog: QuickLinkCatalog) -> some View {
        Picker("链接来源", selection: $showingPersonalLinks) {
            Text(catalog.title).lineLimit(1).tag(false)
            Text("我的链接").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private func personalLinks(showTitle: Bool, leading: AnyView? = nil) -> some View {
        QuickLinksView(store: store, project: project, open: open, edit: edit,
                       showTitle: showTitle, embeddedWidth: embeddedWidth, leading: leading,
                       searchFocusRequest: searchFocusRequest)
    }
}

/// Fixed in the popover and on the page; in the window, at least that wide. Only the catalog
/// grows taller: the personal list keeps its own cap, so its window fits it.
private struct LauncherFrame: ViewModifier {
    let width: CGFloat
    let resizable: Bool
    var growsTaller = true

    func body(content: Content) -> some View {
        if resizable {
            content.frame(minWidth: width, maxWidth: .infinity, maxHeight: growsTaller ? .infinity : nil,
                          alignment: .top)
        } else {
            content.frame(width: width)
        }
    }
}

struct QuickLinksPage: View {
    private struct EditRequest: Identifiable {
        let id = UUID()
        let link: QuickLink?
    }

    let project: String?
    var searchFocusRequest = 0
    var showsCatalogChanged: (Bool) -> Void = { _ in }
    @State private var editing: EditRequest?

    var body: some View {
        let links = QuickLinksWindow.shared
        WorkspacePage { width in
            QuickLinksLauncher(
                store: links.store, catalog: links.catalog, project: project,
                open: { NSWorkspace.shared.open($0) }, embeddedWidth: width,
                searchFocusRequest: searchFocusRequest, showsCatalogChanged: showsCatalogChanged
            ) { link in
                editing = EditRequest(link: link)
            }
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
    var embeddedWidth: CGFloat?
    private var embedded: Bool { embeddedWidth != nil }
    /// What leads the bar, such as the switch between the catalog and these links.
    var leading: AnyView?
    var searchFocusRequest = 0
    @State private var managing = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var sections: [(title: String, links: [QuickLink])] {
        var sections = [(String, [QuickLink])]()
        if let project {
            sections.append(((project as NSString).lastPathComponent, store.links.filter { $0.project == project }))
        }
        if project == nil || !embedded {
            sections.append(("通用", store.links.filter { $0.project == nil }))
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sections.compactMap { title, links in
            let matching = term.isEmpty ? links : links.filter { $0.name.localizedStandardContains(term) }
            return matching.isEmpty ? nil : (title, matching)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceToolbar(horizontalInset: embedded ? 0 : 12) {
                leading
                if showTitle { Text("快捷链接").font(.headline) }
            } trailing: {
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
                    .buttonStyle(.borderedProminent)
                }
            }

            if embedded && (!sections.isEmpty || !query.isEmpty) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("搜索我的链接", text: $query).textFieldStyle(.plain).focused($searchFocused)
                    if !query.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") {
                            query = ""
                            searchFocused = true
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                .padding(7)
                .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
                .frame(maxWidth: 460)
                .padding(.top, 10)
                .onChange(of: searchFocusRequest) { _, _ in searchFocused = true }
            }

            if let error = store.error {
                InlineError(error)
                    .padding(.horizontal, embedded ? 0 : 12)
                    .padding(.top, 8)
            }

            if sections.isEmpty {
                if embedded && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("没有匹配的链接", systemImage: "magnifyingglass")
                        .workspaceEmptyState()
                } else if embedded {
                    ContentUnavailableView(project == nil ? "还没有通用链接" : "该项目还没有链接", systemImage: "link",
                                           description: Text(project == nil
                                             ? "通用链接可在所有项目使用。也可从上方切换到某个项目。"
                                             : "添加后只在这个项目显示。其他链接可在上方切回「通用」。"))
                    .workspaceEmptyState()
                } else {
                    Text("还没有快捷链接")
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            } else if embedded {
                ScrollView { personalGroups.padding(.vertical, BellLayout.inset) }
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

    private var personalGroups: some View {
        let width = embeddedWidth ?? 0
        let columnCount = width >= 760 ? 2 : 1
        let columns = Array(repeating: GridItem(.flexible(), spacing: BellLayout.sectionGap), count: columnCount)
        return VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
            ForEach(sections.indices, id: \.self) { index in
                let section = sections[index]
                VStack(alignment: .leading, spacing: 6) {
                    WorkspaceSectionTitle(title: section.title)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                        ForEach(section.links) { link in
                            row(link)
                        }
                    }
                }
                .toolCard()
            }
        }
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    personalLinkLabel(link)
                        .fixedSize()
                    Spacer(minLength: 0)
                    HStack(spacing: 4) { environmentButtons(link) }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    personalLinkLabel(link)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62, maximum: 94), spacing: 4)],
                              alignment: .leading, spacing: 4) {
                        environmentButtons(link)
                    }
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

    private func personalLinkLabel(_ link: QuickLink) -> some View {
        HStack(spacing: 8) {
            QuickLinkIcon(link: link)
            Text(link.name)
                .lineLimit(2)
                .help(link.name)
        }
    }

    private func rowButton(_ link: QuickLink, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                QuickLinkIcon(link: link)
                Text(link.name).lineLimit(2)
                Spacer(minLength: 4)
                if symbol != "pencil" { ToolEnvironmentBadge(label: "不分环境") }
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
    }

    private func environmentButtons(_ link: QuickLink) -> some View {
        ForEach(link.destinations) { destination in
            if let url = destination.url {
                Button { open(url) } label: {
                    if ToolEnvironment.isProduction(destination.environment) {
                        ToolEnvironmentBadge(label: "正式", production: true)
                            .padding(.horizontal, 2)
                    } else {
                        Text(destination.label)
                            .lineLimit(1)
                            .font(.caption)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("\(link.name)，\(ToolEnvironment.isProduction(destination.environment) ? "正式" : destination.label)")
                .help("\(destination.label) · \(url.absoluteString)")
            }
        }
    }
}
