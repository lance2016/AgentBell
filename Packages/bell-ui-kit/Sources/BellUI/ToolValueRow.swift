import AppKit
import SwiftUI

/// One result of a small tool: its name, the value in code type, selectable, and a
/// button that copies it and says so for a moment.
public struct ToolValueRow: View {
    let title: String
    let value: String

    public init(title: String, value: String) {
        self.title = title
        self.value = value
    }

    public var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(verbatim: value)
                .font(.toolCode)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ToolCopyButton(value: value, label: title)
        }
    }
}

/// A small copy button that turns into a tick for a moment after copying.
public struct ToolCopyButton: View {
    let value: String
    /// What is copied, for VoiceOver and the tooltip.
    let label: String
    @State private var copied = false

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }

    public var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("复制\(label)")
        .accessibilityLabel(copied ? "已复制\(label)" : "复制\(label)")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
