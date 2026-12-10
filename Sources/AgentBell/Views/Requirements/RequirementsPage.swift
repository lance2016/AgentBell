import AppKit
import BellCore
import BellUI
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// 需求: what people asked for, each with where it came from. The list beside the open
/// requirement; narrow, one at a time. New ones are typed in, pasted, imported from files,
/// or come from Feishu.
struct RequirementsPage: View {
    let requirements: RequirementStore
    let tasks: TaskStore
    let chat: FeishuChat
    @Binding var selection: UUID?
    let openTask: (UUID) -> Void

    @State private var scope: Scope = .open
    @State private var composing: Composer?

    /// Which requirements the list shows.
    enum Scope: String, CaseIterable, Identifiable {
        case open, drafts, closed, all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .open: "进行中"
            case .drafts: "草稿"
            case .closed: "已关闭"
            case .all: "全部"
            }
        }

        func includes(_ status: Requirement.Status) -> Bool {
            switch self {
            case .open: status.isOpen
            case .drafts: status == .draft
            case .closed: status == .done || status == .rejected || status == .withdrawn
            case .all: true
            }
        }
    }

    enum Composer: String, Identifiable {
        case manual, paste
        var id: String { rawValue }
    }

    /// Narrower than this, the list and the requirement take turns.
    private static let splitWidth: CGFloat = 640
    private static let listWidth: CGFloat = 320

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < Self.splitWidth
            VStack(spacing: 0) {
                if let failure = requirements.saveFailure {
                    InlineError(failure).padding(BellLayout.inset)
                }
                if narrow {
                    if let requirement = selected {
                        VStack(alignment: .leading, spacing: 0) {
                            Button { selection = nil } label: { Label("全部需求", systemImage: "chevron.left") }
                                .buttonStyle(.borderless)
                                .padding(.horizontal, BellLayout.inset)
                                .padding(.vertical, 8)
                            detail(requirement)
                        }
                    } else {
                        list
                    }
                } else {
                    HStack(spacing: 0) {
                        list.frame(width: Self.listWidth)
                        Divider()
                        if let requirement = selected {
                            detail(requirement)
                        } else {
                            emptyDetail
                        }
                    }
                }
            }
        }
        .sheet(item: $composing) { composer in
            switch composer {
            case .manual:
                ManualRequirementSheet { draft, reporter in
                    let requirement = requirements.add(draft, reporter: reporter, source: manualSource(reporter: reporter, title: nil),
                                                       original: nil, actor: RequirementStore.me, event: "手工录入")
                    show(requirement)
                }
            case .paste:
                PasteRequirementSheet(chat: chat) { drafts, text, reporter, tidied in
                    var first: Requirement?
                    for draft in drafts {
                        let requirement = requirements.add(draft, reporter: reporter,
                                                           source: manualSource(reporter: reporter, title: "粘贴的文字"),
                                                           original: text, actor: RequirementStore.me,
                                                           event: tidied ? "粘贴导入，模型整理" : "粘贴导入")
                        first = first ?? requirement
                    }
                    if let first { show(first) }
                }
            }
        }
    }

    private func count(_ scope: Scope) -> Int {
        requirements.requirements.count { scope.includes($0.status) }
    }

    private var selected: Requirement? {
        selection.flatMap(requirements.requirement)
    }

    private var shown: [Requirement] {
        requirements.requirements
            .filter { scope.includes($0.status) }
            .sorted { left, right in
                if left.status == .new, right.status != .new { return true }
                if right.status == .new, left.status != .new { return false }
                return left.updatedAt > right.updatedAt
            }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("显示", selection: $scope) {
                    ForEach(Scope.allCases) { scope in
                        Text("\(scope.title)  \(count(scope))").tag(scope)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("按状态筛选")
                Spacer(minLength: 0)
                newMenu
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            Divider()
            let rows = shown
            if rows.isEmpty {
                ScrollView {
                    emptyList.fillsPane()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { requirement in
                            RequirementRow(requirement: requirement, picked: requirement.id == selection) {
                                selection = requirement.id
                            }
                        }
                    }
                    .padding(BellLayout.rowInset + 4)
                }
            }
        }
    }

    private var newMenu: some View {
        Menu {
            Button("手动填写…") { composing = .manual }
            Button("粘贴一段文字…") { composing = .paste }
            Button("从文件导入…") { importFiles() }
            Divider()
            Button("在访达中显示需求文件夹") { NSWorkspace.shared.open(requirements.folder) }
        } label: {
            Label("新建", systemImage: "plus")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("新建需求：手动填写、粘贴文字或从文件导入")
    }

    private var emptyList: some View {
        VStack(spacing: 8) {
            Text(scope == .open ? "没有进行中的需求" : "这里还没有需求")
                .font(.rowTitle)
            Text("用「新建」手动填写、粘贴文字或导入文件。飞书里有「提需求」权限的人发「提需求 内容」，确认后也会出现在这里")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
    }

    private var emptyDetail: some View {
        VStack(spacing: 6) {
            Text("选一条需求查看").font(.rowTitle).foregroundStyle(.secondary)
            Text("每条都记着是谁、从哪、什么时候提的，原话也留着")
                .font(.rowDetail)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detail(_ requirement: Requirement) -> some View {
        RequirementDetailView(requirement: requirement, requirements: requirements, tasks: tasks, chat: chat,
                              openTask: openTask) {
            selection = nil
        }
        .id(requirement.id)
    }

    // MARK: Adding

    private func show(_ requirement: Requirement) {
        if !scope.includes(requirement.status) { scope = .all }
        selection = requirement.id
    }

    private func manualSource(reporter: RequirementPerson?, title: String?) -> RequirementSource {
        RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: RequirementStore.me, reporter: reporter, title: title)
    }

    /// Markdown or plain text files, one requirement each: the first heading or the file
    /// name as the title, the text kept as it was.
    private func importFiles() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.allowedContentTypes = [.plainText] + (UTType(filenameExtension: "md").map { [$0] } ?? [])
        picker.message = "选择 Markdown 或纯文本文件，每个文件导入成一条需求"
        picker.prompt = "导入"
        guard picker.runModal() == .OK else { return }
        var last: Requirement?
        for url in picker.urls {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { continue }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let source = RequirementSource(kind: .file, capturedAt: Date(), capturedBy: RequirementStore.me,
                                           title: url.lastPathComponent, details: ["sha256": hash, "path": url.path])
            last = requirements.add(.fromFile(name: url.lastPathComponent, text: text), reporter: nil, source: source,
                                    original: text, actor: RequirementStore.me, event: "从文件 \(url.lastPathComponent) 导入")
        }
        if let last { show(last) }
    }
}

/// One line of the list: code, title and status, then where it came from, who and when.
private struct RequirementRow: View {
    let requirement: Requirement
    let picked: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(requirement.code)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(requirement.title.isEmpty ? "未命名需求" : requirement.title)
                        .font(.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(requirement.status.title)
                        .font(.rowMeta)
                        .foregroundStyle(requirement.status == .new ? Color.bellAccent : .secondary)
                }
                HStack(spacing: 4) {
                    if let source = requirement.sources.first {
                        Image(systemName: source.kind.symbol)
                            .font(.system(size: 10))
                            .accessibilityHidden(true)
                    }
                    Text(meta)
                        .lineLimit(1)
                }
                .font(.rowMeta)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(picked ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.rowRadius, style: .continuous))
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var meta: String {
        let source = requirement.sources.first?.summary
        let who = requirement.reporter.flatMap { $0.name.isEmpty ? nil : $0.name }
        let when = requirement.createdAt.formatted(.relative(presentation: .named))
        return [source, who, when].compactMap { $0 }.joined(separator: " · ")
    }
}
