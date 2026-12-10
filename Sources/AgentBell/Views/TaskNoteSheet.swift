import BellCore
import BellUI
import SwiftUI

/// The task's note under its heading, drawn from its Markdown and cut to a few lines with
/// 展开 for the rest. Clicking it opens `TaskNoteSheet`; an edit not saved yet waits in
/// `PanelState.taskDrafts`, so it outlives the panel going away.
struct TaskNoteView: View {
    let note: String
    let key: TaskDraftKey
    let state: PanelState

    @ViewState private var hovered = false
    @ViewState private var flashing = false
    @ViewState private var expanded = false
    @ViewState private var wholeHeight: CGFloat = 0
    @ViewState private var foldedHeight: CGFloat = 0

    /// Folded, the note shows its first blocks, each cut to a few lines with an ellipsis,
    /// so no line is ever sliced through.
    static let foldedBlocks = 3
    static let foldedLines = 2

    private var cut: Bool { wholeHeight > foldedHeight + 1 }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Button(action: edit) {
                HStack(alignment: .top, spacing: 6) {
                    content
                    // Says the note can be edited, where the pointer is.
                    Image(systemName: "pencil")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .opacity(hovered ? 1 : 0)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .background {
                shape.fill(flashing ? Color.greenLamp.opacity(0.16)
                           : Color.primary.opacity(hovered ? BellLayout.hoverOpacity : 0))
            }
            .onHover { hovered = $0 }
            .help("点击编辑，支持 Markdown")
            .accessibilityLabel(note.isEmpty ? "添加任务说明" : "任务说明：\(note)")
            .accessibilityHint("在弹窗里编辑")
            // Reading the rest is not editing it.
            if cut || expanded {
                Button { expanded.toggle() } label: {
                    Text(expanded ? "收起" : "展开")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .frame(height: BellLayout.inlineControlSize)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .fixedSize()
                .accessibilityLabel(expanded ? "收起说明" : "展开说明")
            }
        }
        // The text lines up with the labels around it; the surface reaches past it.
        .padding(.horizontal, -6)
        .onChange(of: state.savedDraft) { _, saved in
            guard saved == key else { return }
            flashing = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.easeOut(duration: 0.4)) { flashing = false }
                if state.savedDraft == key { state.savedDraft = nil }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if note.isEmpty {
            Text("添加任务说明…")
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
        } else {
            Group {
                if expanded {
                    MarkdownReport(note, selectable: false)
                } else {
                    MarkdownReport(note, selectable: false, maxBlocks: Self.foldedBlocks)
                        .lineLimit(Self.foldedLines)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foldedHeight = $0 }
                }
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            // The whole note, measured out of sight, tells whether folding hid anything.
            .background(alignment: .top) {
                MarkdownReport(note, selectable: false)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
            }
        }
    }

    private func edit() {
        if state.taskDrafts[key] == nil { state.taskDrafts[key] = note }
    }
}

/// Writing the task's note: its Markdown source with format buttons, or how it reads.
/// 保存 (⌘↩) writes it; 取消 (Esc) drops the edit, asking first when there is one.
struct TaskNoteSheet: View {
    @Binding var text: String
    /// The note as saved, to tell whether 取消 would lose an edit.
    let saved: String
    let save: () -> Void
    let cancel: () -> Void

    private enum Mode { case edit, preview }

    @ViewState private var mode = Mode.edit
    @ViewState private var handle = MarkdownEditorHandle()
    /// The window the sheet hangs from: the sheet stays inside the menu bar panel.
    @ViewState private var parentSize: CGSize?
    @ViewState private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("任务说明").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Picker("显示", selection: $mode) {
                    Text("编辑").tag(Mode.edit)
                    Text("预览").tag(Mode.preview)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(16)
            CardDivider()
            Group {
                switch mode {
                case .edit:
                    VStack(spacing: 0) {
                        MarkdownFormatBar(handle: handle)
                        CardDivider()
                        MarkdownEditor(text: $text, handle: handle)
                    }
                case .preview:
                    ScrollView { preview.padding(16) }
                }
            }
            // The heading and the buttons take about 110 pt of the height the sheet may have.
            .frame(idealHeight: 360, maxHeight: SheetHeight.limit(parent: parentSize?.height) - 110)
            CardDivider()
            footer
        }
        .frame(width: SheetHeight.width(560, parent: parentSize?.width))
        .background(SheetParentSize { parentSize = $0 })
        .confirmationDialog("放弃对任务说明的修改？", isPresented: $confirmingDiscard) {
            Button("放弃修改", role: .destructive, action: cancel)
            Button("继续编辑", role: .cancel) {}
        }
    }

    @ViewBuilder private var preview: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("还没有内容")
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            MarkdownReport(text)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("支持 Markdown：标题、列表、代码、链接和表格")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("取消") {
                if text == saved { cancel() } else { confirmingDiscard = true }
            }
            .keyboardShortcut(.cancelAction)
            Button("保存", action: save)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .help("保存（⌘↩）")
        }
        .padding(12)
    }
}
