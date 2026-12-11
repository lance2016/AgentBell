import AppKit
import BellUI
import SwiftUI
import UniformTypeIdentifiers

struct QuickLinkEditor: View {
    let store: QuickLinkStore
    let existing: QuickLink?
    let project: String?
    /// Told the scope the link was saved to.
    let saved: (String?) -> Void
    let close: () -> Void

    @State private var draft: QuickLink
    @Environment(\.presentOpenPanel) private var openPanel
    @State private var confirmingDelete = false
    @State private var fetchingIcon = false
    @State private var iconMessage: String?
    @FocusState private var nameFocused: Bool

    /// Each symbol with the name VoiceOver reads for it.
    private static let symbols: [(name: String, label: String)] = [
        ("link", "链接"), ("globe", "地球"), ("chevron.left.forwardslash.chevron.right", "代码"),
        ("terminal", "终端"), ("server.rack", "服务器"), ("doc.text", "文档"), ("chart.bar", "图表"),
        ("ant", "虫子"), ("gearshape", "齿轮"), ("books.vertical", "书架"), ("shippingbox", "包裹"),
        ("point.3.connected.trianglepath.dotted", "节点"),
    ]

    init(store: QuickLinkStore, existing: QuickLink?, project: String?,
         saved: @escaping (String?) -> Void = { _ in }, close: @escaping () -> Void) {
        self.store = store
        self.existing = existing
        self.project = project
        self.saved = saved
        self.close = close
        _draft = State(initialValue: existing ?? QuickLink(project: project))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名称", text: $draft.name, prompt: Text("例如 Phoenix 日志"))
                        .focused($nameFocused)
                    // Without a project there is one scope, so no choice to show, as in the command editor.
                    let projects = Set([project, existing?.project].compactMap { $0 }).sorted()
                    if !projects.isEmpty {
                        Picker("显示范围", selection: $draft.project) {
                            Text("通用").tag(nil as String?)
                            ForEach(projects, id: \.self) { root in
                                Text((root as NSString).lastPathComponent).tag(Optional(root))
                            }
                        }
                    }
                }
                Section("网址") {
                    ForEach($draft.destinations) { $destination in
                        HStack(spacing: 8) {
                            if draft.usesEnvironmentButtons {
                                TextField("环境名", text: $destination.environment, prompt: Text("开发 / 测试"))
                                    .labelsHidden()
                                    .frame(width: 78)
                            }
                            TextField("网址", text: $destination.address, prompt: Text("https://…"))
                                .labelsHidden()
                            if draft.destinations.count > 1 {
                                Button("移除地址", systemImage: "minus.circle") {
                                    draft.destinations.removeAll { $0.id == destination.id }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                            }
                        }
                        if let problem = draft.problem(with: destination) {
                            InlineError(problem)
                        }
                    }
                    Button("添加环境", systemImage: "plus") {
                        draft.destinations.append(.init())
                    }
                    .buttonStyle(.borderless)
                }
                Section("图标") {
                    Picker("来源", selection: $draft.icon) {
                        ForEach(QuickLink.Icon.allCases, id: \.self) { icon in
                            Text(icon.label).tag(icon)
                        }
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 10) {
                        QuickLinkIcon(link: draft, size: 24)
                        switch draft.icon {
                        case .website:
                            Button("读取网站图标", action: fetchIcon)
                                .disabled(fetchingIcon || draft.iconURLs.isEmpty)
                            if fetchingIcon { ProgressView().controlSize(.small) }
                        case .symbol:
                            Picker("系统图标", selection: $draft.symbol) {
                                ForEach(Self.symbols, id: \.name) { symbol in
                                    Image(systemName: symbol.name).accessibilityLabel(symbol.label).tag(symbol.name)
                                }
                            }
                            .labelsHidden()
                        case .image:
                            Button("选择图片…", action: chooseImage)
                        }
                    }
                    if let iconMessage {
                        Text(iconMessage).font(.caption).foregroundStyle(.secondary)
                    } else if draft.icon == .image && draft.iconData == nil {
                        InlineError("选一张图片，或换一种图标来源")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if existing != nil {
                    Button("删除…", role: .destructive) { confirmingDelete = true }
                }
                if let error = store.error {
                    Text(error).font(.caption).foregroundStyle(Color.bellRed)
                }
                Spacer()
                Button("取消", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.validated == nil)
                    // Blank fields are not marked in red, so the button says what it waits for.
                    .help(draft.validated == nil ? "填好名称和网址后才能保存" : "保存（↩）")
            }
            .padding(12)
        }
        .onAppear { nameFocused = true }
        .onChange(of: draft.icon) {
            draft.iconData = nil
            iconMessage = nil
        }
        .onChange(of: draft.iconURLs) {
            if draft.icon == .website { draft.iconData = nil }
            iconMessage = nil
        }
        .alert("删除「\(draft.name)」？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if store.remove(draft.id) { close() }
            }
        }
    }

    private func chooseImage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = "选择"
        openPanel(picker) { urls in
            guard let url = urls.first, draft.icon == .image else { return }
            if let image = WebsiteIcon.importImage(url) {
                draft.iconData = image
                iconMessage = nil
            } else {
                iconMessage = "无法读取图片，请选择 12 MB 以内的 PNG、JPEG 或其他常用图片。"
            }
        }
    }

    private func fetchIcon() {
        let source = draft
        fetchingIcon = true
        iconMessage = nil
        Task {
            let data = await WebsiteIcon.find(in: source.iconURLs)
            fetchingIcon = false
            guard draft.matchesWebsiteIcon(of: source) else { return }
            if let data {
                draft.iconData = data
            } else {
                iconMessage = "没找到可用的网站图标，可以选系统图标或本地图片。"
            }
        }
    }

    private func save() {
        guard let link = draft.validated, store.save(link) else { return }
        if link.icon == .website, link.iconData == nil {
            store.fetchWebsiteIcon(for: link)
        }
        saved(link.project)
        close()
    }
}

@MainActor
public final class QuickLinksWindow {
    public static let shared = QuickLinksWindow()
    public let store = QuickLinkStore()
    public let catalogStore = QuickLinkCatalogStore()
    var catalog: QuickLinkCatalog? { catalogStore.catalog }
    private var window: NSWindow?

    public func show(project: String?) {
        show(project: project, personalLinks: false)
    }

    private func show(project: String?, personalLinks: Bool) {
        let launcher = QuickLinksLauncher(store: store, catalog: catalog, project: project, open: { [weak self] url in
            self?.close()
            NSWorkspace.shared.open(url)
        }, startInPersonalLinks: personalLinks, resizable: true) { [weak self] link in
            self?.edit(link, project: project, returnToList: true)
        }
        // Esc closes the window, as it does the popover; the editor has its own 取消 for it.
        .background {
            Button("关闭") { [weak self] in self?.close() }
                .keyboardShortcut(.cancelAction)
                .hidden()
        }
        let width = catalog == nil ? QuickLinksLauncher.personalWidth : QuickLinksLauncher.catalogWidth
        // The personal list sets its own height; the catalog keeps room for a few rows.
        present(launcher, size: NSSize(width: width, height: 480),
                minSize: NSSize(width: width, height: catalog == nil ? 0 : 320), fitting: true)
    }

    func edit(_ link: QuickLink?, project: String?, returnToList: Bool = false) {
        present(QuickLinkEditor(store: store, existing: link, project: project) { [weak self] in
            if returnToList { self?.show(project: project, personalLinks: true) } else { self?.close() }
        }, size: NSSize(width: 460, height: 460), minSize: NSSize(width: 420, height: 360))
    }

    private func present<V: View>(_ view: V, size: NSSize, minSize: NSSize, fitting: Bool = false) {
        let window = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                                        backing: .buffered, defer: false)
        let wasVisible = window.isVisible
        window.title = "快捷链接"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentMinSize = minSize
        let host = NSHostingController(rootView: view)
        window.contentViewController = host
        window.setContentSize(fitting ? host.sizeThatFits(in: size) : size)
        if !wasVisible { window.center() }
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func close() {
        window?.close()
        window = nil
    }
}
