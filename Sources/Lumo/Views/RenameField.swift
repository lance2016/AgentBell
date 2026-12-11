import AppKit
import BellUI
import SwiftUI

/// A session's or a task's name edited in place: the field as wide as the name, then save
/// and cancel right after it. Return saves, Esc cancels (the panel's key handler turns it
/// into `onCancel`). A blank name cannot be saved unless there is an `original` to go back
/// to, and an unchanged one closes without saving.
struct RenameField: View {
    enum Size {
        case row, heading, taskHeading

        var font: Font {
            switch self {
            case .row: .sessionTitle
            case .heading: .system(size: 17, weight: .semibold)
            case .taskHeading: .system(size: 22, weight: .semibold)
            }
        }
        var height: CGFloat { self == .row ? 22 : 30 }
    }

    let title: String
    let size: Size
    /// The name a blank field saves back to, shown as its placeholder; nil where a name
    /// cannot be blank, as for a task.
    var original: String? = nil
    var placeholder = "会话名称"
    var help = "只改 \(AppBrand.displayName) 里显示的名字，Claude Code 里的会话名不变"
    /// Throws when the name could not be saved; the field then stays open with the error.
    let onSave: (String) throws -> Void
    let onCancel: () -> Void

    @State private var draft = ""
    @State private var error: String?
    /// Set once a save went through, so a second Return or click does nothing.
    @State private var saved = false
    @FocusState private var focused: Bool

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                field
                SaveButton(size: size.height, enabled: !trimmed.isEmpty || original != nil, action: save)
                CancelButton(size: size.height, action: onCancel)
                // The field keeps to its text, so the buttons stay beside the name.
                Spacer(minLength: 0)
            }
            if let error {
                Text(error)
                    .font(.rowDetail)
                    .foregroundStyle(Color.bellRed)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            draft = title
            focused = true
        }
        .onChange(of: focused) { _, isFocused in
            // Once the field holds the focus, select the old name so typing replaces it. Sent
            // to its own editor, not down the responder chain, which may end elsewhere.
            guard isFocused, draft == title else { return }
            Task { @MainActor in
                guard focused, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor
                else { return }
                editor.selectAll(nil)
            }
        }
    }

    /// Sized by a hidden copy of the text: as wide as what is typed, with room for the
    /// cursor, and no wider than the row allows.
    private var field: some View {
        Text(draft.isEmpty ? original ?? placeholder : draft)
            .font(size.font)
            .lineLimit(1)
            .padding(.trailing, 16)
            .frame(minWidth: 80, alignment: .leading)
            .hidden()
            .overlay(alignment: .leading) {
                TextField(original ?? placeholder, text: $draft)
                    .textFieldStyle(.plain)
                    .font(size.font)
                    .focused($focused)
                    .onSubmit(save)
            }
            .padding(.horizontal, size == .row ? 6 : 8)
            .frame(height: size.height)
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
                    .strokeBorder(Color.bellAccent, lineWidth: BellLayout.focusRingWidth)
            }
            .help(original == nil ? help : help + "；清空后保存即恢复原名")
            .accessibilityLabel(placeholder)
    }

    private func save() {
        guard !saved, !trimmed.isEmpty || original != nil else { return }
        // Blank with no name given in LUMO is the original already.
        guard trimmed != title, !(trimmed.isEmpty && title == original) else { onCancel(); return }
        do {
            try onSave(trimmed)
            saved = true
        } catch {
            self.error = "名字没保存：\(error.localizedDescription)"
        }
    }
}
