import AppKit
import BellCore
import SwiftUI
import UniformTypeIdentifiers

/// The box for a new issue: paste the text, drop in screenshots or files, say where it
/// came from. The first line becomes the title, so recording one takes seconds.
struct IssueComposer: View {
    /// A line above the box, such as which project a new task is for.
    var context: String?
    var saveTitle = "记下"
    /// Something else still missing, such as the folder to start a session in.
    var blocked = false
    let onSave: (TaskIssue, [IssueAttachment]) -> Void
    let onCancel: () -> Void

    @ViewState private var text = ""
    @ViewState private var source = TaskIssue.Source.bug
    @ViewState private var attachments: [IssueAttachment] = []
    @ViewState private var dropTargeted = false
    @FocusState private var focused: Bool

    private var canSave: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let context {
                Text(context).font(.rowDetail).foregroundStyle(.secondary)
            }
            editor
            if !attachments.isEmpty {
                AttachmentChips(names: attachments.map(\.name)) { index in attachments.remove(at: index) }
            }
            // One row where it fits, else the buttons go under the options.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    options
                    Spacer(minLength: 0)
                    buttons
                }
                VStack(alignment: .leading, spacing: 8) {
                    options
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        buttons
                    }
                }
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            IssueAttachment.load(providers) { attachments += $0 }
            return true
        }
        .onAppear { focused = true }
    }

    private var options: some View {
        HStack(spacing: 8) {
            Picker("来源", selection: $source) {
                ForEach(TaskIssue.Source.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .help("问题从哪里来")
            AttachMenu { attachments += $0 }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("取消", action: onCancel)
                .help("Esc")
            Button(saveTitle, action: save)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave || blocked)
                .help("⌘↩")
        }
        .fixedSize()
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .accessibilityLabel("问题描述")
            if text.isEmpty {
                Text("贴进问题描述，第一行作标题。截图和文件可以直接拖进来。")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 72, maxHeight: 160)
        .padding(6)
        .background(BellLayout.controlFill, in: shape)
        .overlay {
            shape.strokeBorder(focused || dropTargeted ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 2)
        }
    }

    private func save() {
        guard canSave, !blocked else { return }
        var issue = TaskIssue(text: text, source: source, createdAt: Date())
        if issue.title.isEmpty { issue.title = attachments.first?.name ?? "未命名问题" }
        onSave(issue, attachments)
    }
}

/// Adding files to an issue: pick them, or paste a screenshot from the clipboard.
struct AttachMenu: View {
    let add: ([IssueAttachment]) -> Void

    var body: some View {
        Menu {
            Button("选择文件…", systemImage: "doc") { add(Self.chooseFiles()) }
            // Always enabled: the clipboard changes without the view knowing.
            Button("粘贴截图", systemImage: "doc.on.clipboard") {
                if let image = IssueAttachment.pastedImage() {
                    add([image])
                } else {
                    NSSound.beep()
                }
            }
        } label: {
            Image(systemName: "paperclip")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("添加截图或文件，也可以直接拖进来")
        .accessibilityLabel("添加附件")
    }

    @MainActor private static func chooseFiles() -> [IssueAttachment] {
        let panel = NSOpenPanel()
        panel.title = "添加附件"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map(IssueAttachment.file)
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
        case .bug: "测试 bug"
        case .jira: "Jira"
        case .review: "评审意见"
        case .request: "需求补充"
        case .followUp: "待跟进"
        case .other: "其他"
        }
    }
}

extension TaskIssue.Status {
    var title: String {
        switch self {
        case .open: "待处理"
        case .resolved: "已解决"
        case .dropped: "不处理"
        }
    }
}
