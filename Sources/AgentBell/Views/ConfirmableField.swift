import SwiftUI

/// A task's next step or note: plain text until clicked, then a field with the same save
/// and cancel squares as `RenameField`; ⌘↩ saves, as ↩ starts a new line. Nothing is saved until confirmed. Clicking elsewhere leaves the edit waiting, ring
/// and buttons still showing, neither saved nor lost; the draft lives in `PanelState`.
/// Left without a change, it goes back to plain text.
struct ConfirmableField: View {
    let key: TaskDraftKey
    let text: String
    let placeholder: String
    let font: Font
    let state: PanelState
    let tasks: TaskStore
    /// Lines shown while reading, with 展开 for the rest; the field shows all of it.
    var lines: Int? = nil

    @FocusState private var focused: Bool
    @ViewState private var hovered = false
    @ViewState private var flashing = false
    /// The whole text shown while reading, past `lines`.
    @ViewState private var expanded = false
    /// The text runs past `lines`: the heights it takes cut and whole.
    @ViewState private var cutHeight: CGFloat = 0
    @ViewState private var wholeHeight: CGFloat = 0

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
    }

    var body: some View {
        Group {
            if state.taskDrafts[key] != nil { editor } else { reading }
        }
        // The text lines up with the labels around it; the surface reaches past it.
        .padding(.horizontal, -6)
        .onChange(of: focused) { _, focused in
            if focused {
                state.focusedDraft = key
                return
            }
            if state.focusedDraft == key { state.focusedDraft = nil }
            // Opened only to read or left as it was: nothing waits to be confirmed.
            if state.taskDrafts[key] == text { state.taskDrafts[key] = nil }
        }
        .onChange(of: state.draftToFocus, initial: true) { _, wanted in
            guard wanted == key else { return }
            state.draftToFocus = nil
            // After the field is on screen, or the focus is lost.
            Task { @MainActor in focused = true }
        }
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

    private var cut: Bool { lines != nil && wholeHeight > cutHeight + 1 }

    private var reading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Button { state.beginDraft(key, from: text) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(text.isEmpty ? placeholder : text)
                        .font(font)
                        .foregroundStyle(text.isEmpty ? .tertiary : .primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(expanded ? nil : lines)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cutHeight = $0 }
                        // The whole text, unseen, to tell whether `lines` cut it.
                        .background(alignment: .topLeading) {
                            if lines != nil {
                                Text(text)
                                    .font(font)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden()
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
                            }
                        }
                    // Says the text can be edited, where the pointer is.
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
            .help("点击编辑")
            .accessibilityLabel(text.isEmpty ? placeholder : text)
            .accessibilityHint("编辑")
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
    }

    private var editor: some View {
        HStack(alignment: .top, spacing: 6) {
            TextField(placeholder, text: Binding(
                get: { state.taskDrafts[key] ?? "" },
                // The field hands back its text once more as it loses the focus; after ✅ or
                // ❌ that must not bring the draft back.
                set: { if state.taskDrafts[key] != nil { state.taskDrafts[key] = $0 } }
            ), axis: .vertical)
                .textFieldStyle(.plain)
                .font(font)
                .lineLimit(1...12)
                .focused($focused)
                .padding(.vertical, 4)
            SaveButton(size: 22, enabled: true, help: "保存（⌘↩）") {
                focused = false
                state.commitDraft(key, to: tasks)
            }
            .padding(.top, 2)
            CancelButton(size: 22) {
                focused = false
                state.cancelDraft(key)
            }
            .padding(.top, 2)
        }
        .padding(.leading, 6)
        .padding(.trailing, 2)
        .background(Color(nsColor: .textBackgroundColor), in: shape)
        .overlay {
            // A thin accent line while typing; amber while an edit waits unconfirmed.
            shape.strokeBorder(focused ? Color.bellAccent.opacity(0.8) : Color.amberText.opacity(0.7), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}
