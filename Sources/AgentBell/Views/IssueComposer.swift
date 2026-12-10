import AppKit
import BellCore
import BellUI
import SwiftUI
import UniformTypeIdentifiers

struct IssueDraft {
    let id = UUID()
    var text = ""
    var source = TaskIssue.Source.bug
    var attachments: [IssueAttachment] = []
    /// The repository picked by hand; until then the composer's default holds.
    var repository: String?
    var repositoryPicked = false
}

/// The box for a new issue: paste the text, drop in screenshots or files, say where it
/// came from. The first line becomes the title, so recording one takes seconds.
struct IssueComposer: View {
    /// A line above the box, such as which project a new task is for.
    var context: String?
    var saveTitle = "保存问题"
    /// Something else still missing, such as the folder to start a session in.
    var blocked = false
    /// The task's repositories when it spans several, to say which the issue is about.
    var repositories: [String] = []
    /// The one picked to start with, such as the repository of the session it is
    /// recorded from; nil for the whole task.
    var defaultRepository: String?
    let onSave: (TaskIssue, [IssueAttachment]) -> Void
    let onCancel: () -> Void

    @Binding var draft: IssueDraft
    @ViewState private var dropTargeted = false
    @FocusState private var focused: Bool

    private var canSave: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let context {
                Text(context).font(.rowDetail).foregroundStyle(.secondary)
            }
            IssueSourceControl(source: $draft.source)
            if !repositories.isEmpty {
                RepositoryPicker(repositories: repositories, selection: repository)
            }
            editor
            if !draft.attachments.isEmpty {
                AttachmentChips(names: draft.attachments.map(\.name)) { index in
                    draft.attachments.remove(at: index)
                }
            }
            AttachmentControls { draft.attachments += $0 }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                buttons
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            let current = draft
            draft = current
            IssueAttachment.load(providers) {
                if draft.id == current.id { draft.attachments += $0 }
            }
            return true
        }
        .onAppear { focused = true }
    }

    private var repository: Binding<String?> {
        Binding(get: {
            let picked = draft.repositoryPicked ? draft.repository : defaultRepository
            return picked.flatMap { repositories.contains($0) ? $0 : nil }
        }, set: {
            draft.repository = $0
            draft.repositoryPicked = true
        })
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("收起", action: onCancel)
                .help("Esc")
            Button(action: save) {
                HStack(spacing: 6) {
                    Text(saveTitle)
                    KeyCap(keys: "⌘↩")
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .disabled(!canSave || blocked)
            .help(!canSave ? "先写下问题，或加一个附件" : blocked ? "先选好开会话的目录" : "⌘↩")
        }
        .fixedSize()
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $draft.text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .accessibilityLabel("问题描述")
            if draft.text.isEmpty {
                Text("第一行写标题，下方补充描述或复现步骤")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 72, maxHeight: 160)
        .padding(6)
        .background(BellLayout.controlFill, in: shape)
        .overlay {
            shape.strokeBorder(focused || dropTargeted ? BellLayout.focusRing : BellLayout.hairline)
                .allowsHitTesting(false)
        }
    }

    private func save() {
        guard canSave, !blocked else { return }
        var issue = TaskIssue(text: draft.text, source: draft.source, createdAt: Date())
        if issue.title.isEmpty { issue.title = draft.attachments.first?.name ?? "未命名问题" }
        issue.repository = repositories.isEmpty ? nil : repository.wrappedValue
        onSave(issue, draft.attachments)
    }
}

/// The same source control for a draft and for an existing issue. It opens inside
/// the form so it can be used in both the window and the menu bar panel.
struct IssueSourceControl: View {
    @Binding var source: TaskIssue.Source
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("来源").foregroundStyle(.secondary)
                    Text(source.title)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(expanded ? "已展开" : "已收起")
            if expanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), alignment: .leading)], spacing: 6) {
                    ForEach(TaskIssue.Source.allCases, id: \.self) { option in
                        Button {
                            source = option
                            expanded = false
                        } label: {
                            if option == source {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                        .accessibilityAddTraits(option == source ? .isSelected : [])
                    }
                }
            }
        }
        .font(.rowDetail)
    }
}

struct AttachmentControls: View {
    let add: ([IssueAttachment]) -> Void

    @Environment(\.presentTaskOpenPanel) private var presentOpenPanel
    @State private var pasteFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button("添加附件…", systemImage: "paperclip", action: chooseFiles)
                    .help("选择文件，也可以直接拖到编辑区")
                Button("粘贴截图") {
                    let image = IssueAttachment.pastedImage()
                    pasteFailed = image == nil
                    if let image { add([image]) }
                }
            }
            if pasteFailed {
                Text("剪贴板里没有图片").font(.rowMeta).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "添加附件"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        pasteFailed = false
        presentOpenPanel(panel) { urls in add(urls.map(IssueAttachment.file)) }
    }
}

private enum TaskOpenPanelPresenter: EnvironmentKey {
    static let defaultValue: @MainActor (NSOpenPanel, @escaping @MainActor ([URL]) -> Void) -> Void = { panel, complete in
        panel.begin { response in
            if response == .OK { complete(panel.urls) }
        }
    }
}

/// Present file pickers from the workspace or a standalone editor.
extension EnvironmentValues {
    var presentTaskOpenPanel: @MainActor (NSOpenPanel, @escaping @MainActor ([URL]) -> Void) -> Void {
        get { self[TaskOpenPanelPresenter.self] }
        set { self[TaskOpenPanelPresenter.self] = newValue }
    }
}

/// Files waiting to be added, each with a way to take it out again.
struct AttachmentChips: View {
    let names: [String]
    let remove: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 6) {
                    Image(systemName: IssueDocument.isImage(name) ? "photo" : "doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(name).font(.rowDetail).lineLimit(1).truncationMode(.middle)
                    Button { remove(index) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除 \(name)")
                }
            }
        }
    }
}

extension IssueAttachment {
    /// The clipboard's image as PNG, named by the time it was pasted.
    static func pastedImage(at date: Date = Date()) -> IssueAttachment? {
        guard let image = NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage,
              let data = png(image) else { return nil }
        return .image(data, name: "截图-\(stamp(date)).png")
    }

    /// Dropped files as they are; dropped images that are no file (from a browser) as PNG.
    @MainActor static func load(_ providers: [NSItemProvider], into add: @escaping @MainActor ([IssueAttachment]) -> Void) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in add([.file(url)]) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                    guard let image = image as? NSImage, let data = png(image) else { return }
                    Task { @MainActor in add([.image(data, name: "图片-\(stamp(Date())).png")]) }
                }
            }
        }
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HHmmss"
        return formatter.string(from: date)
    }
}

extension TaskIssue.Source {
    var title: String {
        switch self {
        case .bug: "测试缺陷"
        case .jira: "Jira"
        case .review: "评审意见"
        case .request: "需求补充"
        case .followUp: "待跟进"
        case .other: "其他"
        }
    }
}

