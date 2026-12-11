import AppKit
import BellUI
import SwiftUI

/// The bar at the bottom of a page that hands words to Claude: what it does on the left, as
/// a verb, and ↑ to send. Kept apart from the header's ＋ on purpose: ＋ makes an item at
/// once, this asks Claude for work that takes a while. ↩ sends, ⇧↩ or ⌥↩ starts a line.
struct AskComposer<Footer: View>: View {
    /// What Claude will do, such as `问 robot` or `整理成需求`.
    let verb: String
    let prompt: String
    let help: String
    /// Takes the words; false keeps them in the field, when nothing was started.
    let send: (String) -> Bool
    /// Under the field, given what is typed: what Claude will read besides the words.
    @ViewBuilder let footer: (String) -> Footer

    @State private var text = ""
    @FocusState private var writing: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verb)
                        .font(.rowDetail.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    TextField(prompt, text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .lineLimit(1...6)
                        .focused($writing)
                        .onKeyPress(keys: [.return], phases: .down) { press in handleReturn(press.modifiers) }
                        .accessibilityLabel(verb)
                }
                .padding(.vertical, 4)
                sendButton
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(writing ? BellLayout.focusRing : BellLayout.hairline, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { writing = true }
            footer(text)
                .font(.rowMeta)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
        }
        .padding(.horizontal, BellLayout.inset)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .overlay(alignment: .top) { CardDivider() }
    }

    private var sendButton: some View {
        let ready = !trimmed.isEmpty
        return Button(action: submit) {
            Image(systemName: "arrow.up")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ready ? Color.white : Color.secondary)
                .frame(width: 24, height: 24)
                .background(ready ? Color.bellAccent : BellLayout.controlFill, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .accessibilityLabel("发送")
        .help(help + "（↩）")
    }

    private func handleReturn(_ modifiers: EventModifiers) -> KeyPress.Result {
        let editor = NSApp.keyWindow?.firstResponder as? NSTextView
        // Chinese input still choosing its characters: the return is the input method's.
        guard editor?.hasMarkedText() != true else { return .ignored }
        if modifiers.contains(.shift) || modifiers.contains(.option) {
            // At the cursor, which the binding alone cannot reach.
            editor?.insertNewlineIgnoringFieldEditor(nil)
        } else {
            submit()
        }
        return .handled
    }

    private func submit() {
        guard !trimmed.isEmpty, send(trimmed) else { return }
        text = ""
    }
}
