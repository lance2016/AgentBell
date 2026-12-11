import AppKit
import BellUI
import SwiftUI

public struct QuickLinksButton: View {
    let project: String?
    @State private var showing = false

    public init(project: String?) {
        self.project = project
    }

    public var body: some View {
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
    /// On the page, filling the pane with its content in the page column.
    let embedded: Bool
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
        embedded: Bool = false, searchFocusRequest: Int = 0, resizable: Bool = false,
        showsCatalogChanged: @escaping (Bool) -> Void = { _ in }, edit: @escaping (QuickLink?) -> Void
    ) {
        self.showsCatalogChanged = showsCatalogChanged
        self.store = store
        self.catalog = catalog
        self.project = project
        self.open = open
        self.edit = edit
        self.embedded = embedded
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
                } else if embedded {
                    // On the page the source, the search and the environment share one bar.
                    QuickLinkCatalogView(catalog: catalog, open: open, environment: $environment,
                                         embedded: true, searchFocusRequest: searchFocusRequest,
                                         leading: AnyView(sourcePicker(catalog)))
                } else {
                    WorkspaceToolbar(horizontalInset: 12) {
                        sourcePicker(catalog)
                    } trailing: {
                        EmptyView()
                    }
                    QuickLinkCatalogView(catalog: catalog, open: open, environment: $environment,
                                         searchFocusRequest: searchFocusRequest, fillsHeight: resizable)
                }
            }
            .modifier(LauncherFrame(width: embedded ? nil : Self.catalogWidth, resizable: resizable))
        } else {
            personalLinks(showTitle: !embedded)
                .modifier(LauncherFrame(width: embedded ? nil : Self.personalWidth, resizable: resizable,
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
                       showTitle: showTitle, embedded: embedded, leading: leading,
                       searchFocusRequest: searchFocusRequest)
    }
}

/// Fixed in the popover; in the window, at least that wide; on the page (no width), the
/// whole pane. Only the catalog grows taller: the personal list keeps its own cap, so its
/// window fits it.
private struct LauncherFrame: ViewModifier {
    let width: CGFloat?
    let resizable: Bool
    var growsTaller = true

    func body(content: Content) -> some View {
        if let width = width, !resizable {
            content.frame(width: width)
        } else if let width {
            content.frame(minWidth: width, maxWidth: .infinity, maxHeight: growsTaller ? .infinity : nil,
                          alignment: .top)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// 快捷链接: websites and services, opened per environment, for 通用 or one project, beside
/// the team's catalog.
public enum QuickLinksPage {
    public static let feature = FeaturePage(
        id: "links", title: "快捷链接", symbol: "link", note: "常用网站和服务，按环境一键打开",
        maxWidth: BellLayout.workspaceWidth, searchable: true,
        storedProjects: { QuickLinksWindow.shared.store.links.compactMap(\.project) }
    ) { context in
        QuickLinksPageView(context: context)
    }
}

private struct QuickLinksPageView: View {
    let context: FeatureContext
    /// The team catalog is the same in every project; the scope only narrows my links.
    @State private var showsCatalog = false

    var body: some View {
        VStack(spacing: 0) {
            ProjectScopeBar(project: context.project, projects: context.projects,
                            fixedNote: showsCatalog ? "团队目录不分项目" : nil, select: context.selectProject)
            QuickLinksList(project: context.project, searchFocusRequest: context.searchFocusRequest,
                           selectProject: context.selectProject) {
                showsCatalog = $0
            }
        }
    }
}

private struct QuickLinksList: View {
    private struct EditRequest: Identifiable {
        let id = UUID()
        let link: QuickLink?
    }

    let project: String?
    var searchFocusRequest = 0
    /// Moves the page to the scope a link was saved to, so it never vanishes on saving.
    var selectProject: @MainActor (String?) -> Void = { _ in }
    var showsCatalogChanged: (Bool) -> Void = { _ in }
    @State private var editing: EditRequest?

    var body: some View {
        let links = QuickLinksWindow.shared
        QuickLinksLauncher(
            store: links.store, catalog: links.catalog, project: project,
            open: { NSWorkspace.shared.open($0) }, embedded: true,
            searchFocusRequest: searchFocusRequest, showsCatalogChanged: showsCatalogChanged
        ) { link in
            editing = EditRequest(link: link)
        }
        .sheet(item: $editing) { request in
            QuickLinkEditor(store: links.store, existing: request.link, project: project, saved: { saved in
                if saved != project { selectProject(saved) }
            }) {
                editing = nil
            }
            .frame(width: 460, height: 460)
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
    /// On the page: the bar and the cards keep to the page column, the scroll fills the pane.
    var embedded = false
    /// What leads the bar, such as the switch between the catalog and these links.
    var leading: AnyView?
    var searchFocusRequest = 0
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
            WorkspaceToolbar(horizontalInset: 12, columnWidth: embedded ? BellLayout.workspaceWidth : nil) {
                leading
                if showTitle { Text("快捷链接").font(.headline) }
                // In the bar, as on 密钥 and 常用命令, rather than a row of its own.
                if embedded && (!sections.isEmpty || !query.isEmpty) { searchField }
            } trailing: {
                // On the page the way to add sits with the other actions, as on 常用命令.
                if embedded {
                    Button { edit(nil) } label: {
                        Label("新建链接…", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let error = store.error {
                StoreProblemRow(message: error, file: store.file, unreadable: store.unreadable,
                                reset: store.backUpAndReset)
                    .modifier(PageInset(embedded: embedded))
                    .padding(.top, 8)
            }

            if sections.isEmpty {
                if embedded && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("没有匹配的链接", systemImage: "magnifyingglass")
                        .workspaceEmptyState()
                        .pageColumn()
                } else if embedded {
                    ContentUnavailableView(project == nil ? "还没有通用链接" : "该项目还没有链接", systemImage: "link",
                                           description: Text(project == nil
                                             ? "通用链接可在所有项目使用。也可从上方切换到某个项目。"
                                             : "添加后只在这个项目显示。其他链接可在上方切回「通用」。"))
                    .workspaceEmptyState()
                    .pageColumn()
                } else {
                    Text("还没有快捷链接")
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            } else if embedded {
                // Fills the pane, so the room beside a wide window scrolls too.
                ScrollView { personalGroups.workspaceColumn() }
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
                    Label("新建链接…", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .padding(4)
            }
        }
        .frame(maxHeight: embedded ? .infinity : nil, alignment: .top)
    }

    /// The same field as 常用命令's and 密钥's.
    private var searchField: some View {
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
        .frame(maxWidth: 320)
        .onChange(of: searchFocusRequest) { _, _ in searchFocused = true }
    }

    private var personalGroups: some View {
        let columns = [GridItem(.adaptive(minimum: BellLayout.toolCardMinWidth), spacing: BellLayout.sectionGap)]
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
        if link.usesEnvironmentButtons {
            EditableLinkRow(link: link, edit: { edit(link) }) { _ in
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
            }
        } else if let url = link.destinations.first?.url {
            EditableLinkRow(link: link, edit: { edit(link) }) { hovering in
                rowButton(link, showsArrow: !hovering) { open(url) }
                    .help(url.absoluteString)
            }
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

    private func rowButton(_ link: QuickLink, showsArrow: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                QuickLinkIcon(link: link)
                Text(link.name).lineLimit(2)
                Spacer(minLength: 4)
                ToolEnvironmentBadge(label: "不分环境")
                if showsArrow {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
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

/// The page column on the page; the popover's own margin elsewhere.
struct PageInset: ViewModifier {
    let embedded: Bool
    var margin: CGFloat = 12

    func body(content: Content) -> some View {
        if embedded {
            content.pageColumn()
        } else {
            content.padding(.horizontal, margin)
        }
    }
}

/// One of the user's links: a pencil shows on hover to edit it, with no mode to enter
/// first. The context menu edits and copies its address; VoiceOver gets both as actions.
private struct EditableLinkRow<Content: View>: View {
    let link: QuickLink
    let edit: () -> Void
    @ViewBuilder let content: (_ hovering: Bool) -> Content

    @State private var hovering = false
    /// A check for a moment after copying, as the catalog's rows show.
    @State private var copied = false

    var body: some View {
        HStack(spacing: 2) {
            content(hovering)
            if copied {
                Image(systemName: "checkmark")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .help("已复制")
                    .accessibilityLabel("已复制")
            } else if hovering {
                Button(action: edit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .foregroundStyle(.secondary)
                .help("编辑")
                .accessibilityLabel("编辑\(link.name)")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("编辑…", action: edit)
            let urls = link.destinations.compactMap { destination in destination.url.map { (destination.label, $0) } }
            if urls.count == 1, let url = urls.first?.1 {
                Button("复制链接") { copy(url) }
            } else if urls.count > 1 {
                Menu("复制链接") {
                    ForEach(urls, id: \.1) { label, url in
                        Button(label) { copy(url) }
                    }
                }
            }
        }
        .accessibilityAction(named: "编辑", edit)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}
