import AppKit
import BellUI
import SwiftUI

/// A page's way to hand words to Claude: a speech bubble in the header that opens a popover
/// with the field. Kept apart from the header's ＋ on purpose: ＋ makes an item at once,
/// this asks Claude for work that takes a while. ⌘L opens it, Esc closes it; what was typed
/// stays in the caller's draft.
struct AskButton<Content: View>: View {
    let title: String
    let symbol: String
    let note: String
    /// Something new to look at, such as an answer not seen yet.
    var dot = false
    /// The popover's body, given a way to close it.
    @ViewBuilder let content: (_ close: @escaping () -> Void) -> Content

    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle()
                            .fill(Color.bellAccent)
                            .frame(width: 6, height: 6)
                            .padding(5)
                    }
                }
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .keyboardShortcut("l", modifiers: .command)
        .accessibilityLabel(title)
        .accessibilityValue(dot ? "有新回答" : "")
        .help("\(note)（⌘L）")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            content { presented = false }
        }
    }
}

/// The field inside an `AskButton`'s popover: the words and ↑ to send, what Claude will read
/// under it. ↩ sends, ⇧↩ or ⌥↩ starts a line. Focused when it appears.
struct AskComposer<Footer: View>: View {
    /// What Claude will do, read out for the field, such as `问 robot`.
    let label: String
    let prompt: String
    let help: String
    @Binding var text: String
    /// Takes the words; false keeps them in the field, when nothing was started.
    let send: (String) -> Bool
    /// Under the field, given what is typed: what Claude will read besides the words.
    @ViewBuilder let footer: (String) -> Footer

    @FocusState private var writing: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(prompt, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(3...6)
                    .focused($writing)
                    .onKeyPress(keys: [.return], phases: .down) { press in handleReturn(press.modifiers) }
                    .accessibilityLabel(label)
                    .padding(.vertical, 4)
                sendButton
            }
            .padding(.leading, 10)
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
                .padding(.leading, 10)
        }
        // The popover's window is not key until it is shown, so focus waits a turn.
        .onAppear { DispatchQueue.main.async { writing = true } }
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
