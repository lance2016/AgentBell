import SwiftUI

/// The accent square with a tick: the field's one prominent control.
public struct SaveButton: View {
    let size: CGFloat
    let enabled: Bool
    var help: String
    let action: () -> Void

    public init(size: CGFloat, enabled: Bool, help: String = "保存（↩）", action: @escaping () -> Void) {
        self.size = size
        self.enabled = enabled
        self.help = help
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "checkmark")
                .font(.system(size: size > 24 ? 13 : 11, weight: .semibold))
                .foregroundStyle(Color(nsColor: .textBackgroundColor))
                .frame(width: size, height: size)
                .background(Color.bellAccent, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel("保存")
    }
}

/// A plain square with a cross, as quiet as the row's other controls.
public struct CancelButton: View {
    let size: CGFloat
    let action: () -> Void

    public init(size: CGFloat, action: @escaping () -> Void) {
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: size > 24 ? 12 : 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .help("取消（Esc）")
        .accessibilityLabel("取消")
    }
}

/// The always-there pencil beside a session's name: faint, darker with a fill on hover.
public struct RenameButton: View {
    let title: String
    let action: () -> Void

    public init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    @ViewState private var hovered = false

    public var body: some View {
        Button(action: action) {
            // Medium: at regular weight the pencil's single stroke reads thinner than ⓘ.
            Image(systemName: "pencil")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovered ? .secondary : .tertiary)
                .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .onHover { hovered = $0 }
        .help("重命名")
        .accessibilityLabel("重命名：\(title)")
    }
}
