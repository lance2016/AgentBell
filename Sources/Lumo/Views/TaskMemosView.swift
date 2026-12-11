import AppKit
import BellCore
import BellUI
import SwiftUI

/// 备忘: SQL, commands and the like kept with the task to look up and copy again, under
/// 备忘. No status, so nothing here counts as open. Each opens in place to edit; edits
/// save as you type.
struct TaskMemosView: View {
    let task: DevTask
    let tasks: TaskStore
    /// Holds whether the box for a memo is open, so Esc closes the box, not the page.
    let state: PanelState
    @Binding var draft: String

    @ViewState private var expanded: Int?
    /// The memo just copied, ticked for a moment.
    @ViewState private var copiedIndex: Int?
    private var adding: Bool { state.addingMemoTo == task.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if adding {
                MemoComposer(repositories: task.repositoryChoices, onSave: { memo in
                    tasks.update(task.id) { $0.adding(memo) }
                    state.addingMemoTo = nil
                    draft = ""
                }, onCancel: { _ = state.cancelTaskForm(in: task) }, text: $draft)
                .padding(12)
            }
            let order = displayOrder
            ForEach(order, id: \.self) { index in
                if index != order.first || adding { CardDivider(leading: 12) }
                row(index)
            }
        }
        .dismissedByEscape(expanded != nil, in: state) { expanded = nil }
        .task(id: copiedIndex) {
            guard copiedIndex != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copiedIndex = nil
        }
    }

    /// Grouped as `memos.md` keeps them: the whole task's first, then each repository's,
    /// so a memo does not jump when the file is read back.
    private var displayOrder: [Int] {
        let order = task.repositories
        return task.memos.indices.sorted { left, right in
            let rank = { (index: Int) in task.memos[index].repository.map { (order.firstIndex(of: $0) ?? order.count) + 1 } ?? 0 }
            return (rank(left), left) < (rank(right), right)
        }
    }

    @ViewBuilder private func row(_ index: Int) -> some View {
        let memo = task.memos[index]
        let isExpanded = expanded == index
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { expanded = isExpanded ? nil : index } label: {
                    MemoSummary(memo: memo, expanded: isExpanded, showsRepository: task.spansRepositories)
                }
                .buttonStyle(BellButtonStyle(radius: 0))
                .accessibilityHint(isExpanded ? "收起" : "展开编辑")
                if !memo.body.isEmpty {
                    let copied = copiedIndex == index
                    // An inline control, sized as the other row buttons (UI_DESIGN.md §2.4).
                    Button {
                        copy(memo.body)
                        copiedIndex = index
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12))
                            .foregroundStyle(copied ? Color.greenLamp : .secondary)
                            .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                    }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                    .help(copied ? "已复制" : "复制内容")
                    .accessibilityLabel(copied ? "已复制" : "复制内容")
                    .padding(.trailing, 8)
                }
            }
            if isExpanded {
                MemoEditor(memo: memo, repositories: task.repositoryChoices, update: { change in
                    tasks.update(task.id) { $0.updatingMemo(at: index, change) }
                }, remove: {
                    expanded = nil
                    tasks.update(task.id) { $0.removingMemo(at: index) }
                })
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The title and the first line of the text.
private struct MemoSummary: View {
    let memo: TaskMemo
    let expanded: Bool
    /// For a task over several repositories: which one the memo is about, before its title.
    var showsRepository = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if showsRepository {
                    Text(memo.repository ?? "通用")
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text(memo.title.isEmpty ? "未命名备忘" : memo.title)
                    .font(.rowTitle)
                    .lineLimit(expanded ? 3 : 1)
                    .multilineTextAlignment(.leading)
            }
            if !expanded, let first = memo.body.split(whereSeparator: \.isNewline).first {
                Text(String(first))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A memo's title and text, edited in place.
private struct MemoEditor: View {
    let memo: TaskMemo
    let repositories: [String]
    let update: ((TaskMemo) -> TaskMemo) -> Void
    let remove: () -> Void

    @ViewState private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("标题", text: binding(\.title))
                .modifier(IssueFieldStyle())
                .accessibilityLabel("标题")
            MultilineField(placeholder: "内容", label: "内容", text: binding(\.body), font: .toolCode,
                           minHeight: 60, maxHeight: 360)
            HStack {
                if !repositories.isEmpty {
                    RepositoryPicker(repositories: repositories, selection: Binding(get: { memo.repository }, set: { repository in
                        update { current in
                            var next = current
                            next.repository = repository
                            return next
                        }
                    }))
                }
                Spacer(minLength: 0)
                Button("删除…", role: .destructive) { confirmingDelete = true }
                    .help("删除这条备忘")
            }
        }
        .confirmationDialog("删除「\(memo.title.isEmpty ? "未命名备忘" : memo.title)」？",
                            isPresented: $confirmingDelete) {
            Button("删除备忘", role: .destructive, action: remove)
            Button("取消", role: .cancel) {}
        }
    }

    private func binding(_ keyPath: WritableKeyPath<TaskMemo, String>) -> Binding<String> {
        Binding(
            get: { memo[keyPath: keyPath] },
            set: { value in
                update { current in
                    var next = current
                    next[keyPath: keyPath] = value
                    return next
                }
            }
        )
    }
}

/// The box for a new memo: paste the text, the first line becomes the title.
private struct MemoComposer: View {
    /// The task's repositories when it spans several, to say which the memo is about.
    let repositories: [String]
    let onSave: (TaskMemo) -> Void
    let onCancel: () -> Void

    @Binding var text: String
    @ViewState private var repository: String?
    @FocusState private var focused: Bool

    private var canSave: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            editor
            HStack(spacing: 8) {
                if !repositories.isEmpty {
                    RepositoryPicker(repositories: repositories, selection: $repository)
                }
                Spacer(minLength: 0)
                Button("收起", action: onCancel)
                    .help("Esc")
                Button { if canSave { onSave(TaskMemo(text: text, repository: repository)) } } label: {
                    HStack(spacing: 6) {
                        Text("保存备忘")
                        KeyCap(keys: "⌘↩")
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .help(canSave ? "⌘↩" : "先写下备忘内容")
            }
        }
        .onAppear { focused = true }
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.toolCode)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .accessibilityLabel("备忘内容")
            if text.isEmpty {
                // The editor's own font, so the text does not jump as typing starts.
                Text("第一行写标题，下方填写备忘内容")
                    .font(.toolCode)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 72, maxHeight: 200)
        .padding(6)
        .background(BellLayout.controlFill, in: shape)
        .overlay { shape.strokeBorder(focused ? BellLayout.focusRing : BellLayout.hairline).allowsHitTesting(false) }
    }
}
