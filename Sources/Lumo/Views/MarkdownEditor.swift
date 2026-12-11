import AppKit
import BellUI
import SwiftUI

/// The editor's text view, for the format buttons to act on its selection.
@MainActor
final class MarkdownEditorHandle {
    fileprivate weak var textView: NSTextView?

    /// Puts the style's marks in at the selection, as one step ⌘Z takes back.
    func apply(_ style: MarkdownStyle) {
        guard let textView else { return }
        let edit = style.edit(textView.string, selection: textView.selectedRange())
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textView.textStorage?.replaceCharacters(
            in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: textView.typingAttributes))
        textView.didChangeText()
        textView.setSelectedRange(edit.selection)
        textView.window?.makeFirstResponder(textView)
    }
}

/// Markdown source in a plain-text view: monospaced, with the quote and dash substitutions
/// that would break the marks turned off. ↩ starts a line.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    let handle: MarkdownEditorHandle

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.string = text
        textView.setAccessibilityLabel("任务说明，Markdown")
        handle.textView = textView
        // Once the sheet is on screen, the cursor goes in at the end.
        Task { @MainActor [weak textView] in
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scroll.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

/// The format buttons over the editor, in three groups: heading; inline marks; lists and
/// quotes. The common ones have the shortcuts other editors give them.
struct MarkdownFormatBar: View {
    let handle: MarkdownEditorHandle

    var body: some View {
        HStack(spacing: 2) {
            button(.heading, "标题", symbol: "number")
            separator
            button(.bold, "加粗", symbol: "bold", key: "b")
            button(.italic, "斜体", symbol: "italic", key: "i")
            button(.code, "代码", symbol: "chevron.left.forwardslash.chevron.right")
            button(.link, "链接", symbol: "link", key: "k")
            separator
            button(.bulletList, "列表", symbol: "list.bullet")
            button(.numberedList, "编号列表", symbol: "list.number")
            button(.quote, "引用", symbol: "text.quote")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var separator: some View {
        Rectangle()
            .fill(BellLayout.hairline)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 4)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func button(_ style: MarkdownStyle, _ name: String, symbol: String, key: Character? = nil) -> some View {
        let label = Button { handle.apply(style) } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .help(key.map { "\(name)（⌘\(String($0).uppercased())）" } ?? name)
        .accessibilityLabel(name)
        if let key {
            label.keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            label
        }
    }
}
