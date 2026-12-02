import AppKit
import BellCore
import SwiftUI

/// 备忘: SQL, commands and the like kept with the task to look up and copy again. No
/// status, so nothing here counts as open. Each opens in place to edit; edits save as
/// you type.
struct TaskMemosView: View {
    let task: DevTask
    let tasks: TaskStore
    /// Holds whether the box for a memo is open, so Esc closes the box, not the page.
    let state: PanelState

    @ViewState private var expanded: Int?
    private var adding: Bool { state.addingMemoTo == task.id }

    var body: some View {
        TaskRecordRow(title: "备忘") {
            if task.memos.isEmpty && !adding {
                Text("SQL、命令、配置这类开发中要反复用的内容")
            } else if !task.memos.isEmpty {
                Text("\(task.memos.count) 条").monospacedDigit()
            }
        } actions: {
            if !adding {
                Button { state.addingMemoTo = task.id } label: {
                    Label("记一条", systemImage: "plus")
                        .font(.rowDetail)
                        .padding(.horizontal, 6)
                        .frame(height: BellLayout.inlineControlSize)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .help("记一段要备查的内容，不算待处理的问题")
            }
        } content: {
            if adding {
                CardDivider(leading: 12)
                MemoComposer(onSave: { memo in
                    tasks.update(task.id) { $0.adding(memo) }
                    state.addingMemoTo = nil
                }, onCancel: { state.addingMemoTo = nil })
                .padding(12)
            }
            ForEach(task.memos.indices, id: \.self) { index in
                CardDivider(leading: 12)
                row(index)
            }
        }
    }

    @ViewBuilder private func row(_ index: Int) -> some View {
        let memo = task.memos[index]
        let isExpanded = expanded == index
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { expanded = isExpanded ? nil : index } label: {
                    MemoSummary(memo: memo, expanded: isExpanded)
                }
                .buttonStyle(BellButtonStyle(radius: 0))
                .accessibilityHint(isExpanded ? "收起" : "展开编辑")
                if !memo.body.isEmpty {
                    Button { copy(memo.body) } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("复制内容")
                    .accessibilityLabel("复制内容")
                    .padding(.trailing, 12)
                }
            }
            if isExpanded {
                MemoEditor(memo: memo, update: { change in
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(memo.title.isEmpty ? "未命名备忘" : memo.title)
                .font(.rowTitle)
                .lineLimit(expanded ? 3 : 1)
                .multilineTextAlignment(.leading)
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
    let update: ((TaskMemo) -> TaskMemo) -> Void
    let remove: () -> Void

    @ViewState private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("标题", text: binding(\.title))
                .modifier(IssueFieldStyle())
                .accessibilityLabel("标题")
            // Set inside the field style, so it wins over the style's own font.
            TextField("内容", text: binding(\.body), axis: .vertical)
                .font(.system(size: 12, design: .monospaced))
                .modifier(IssueFieldStyle())
                .lineLimit(3...24)
                .accessibilityLabel("内容")
            HStack {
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
    let onSave: (TaskMemo) -> Void
    let onCancel: () -> Void

    @ViewState private var text = ""
    @FocusState private var focused: Bool

    private var canSave: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            editor
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("取消", action: onCancel)
                    .help("Esc")
                Button("记下") { if canSave { onSave(TaskMemo(text: text)) } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .help("⌘↩")
            }
        }
        .onAppear { focused = true }
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .accessibilityLabel("备忘内容")
            if text.isEmpty {
                Text("第一行作标题，下面贴 SQL、命令或配置。")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 72, maxHeight: 200)
        .padding(6)
        .background(BellLayout.controlFill, in: shape)
        .overlay { shape.strokeBorder(focused ? BellLayout.focusRing : .clear, lineWidth: 2) }
    }
}
