import AppKit
import BellCore
import SwiftUI

/// A UUID from the database to robot's prefixed short ID, or a short ID back to its UUID.
/// The result follows what is pasted; the prefix is asked for only when there is a UUID
/// to encode, since a short ID carries its own.
struct IDConverterCard: View {
    @AppStorage("idConverter.prefix") private var prefix = "scope"
    @State private var input = ""
    @State private var copyTime: Date?

    private var conversion: Base62ID.Conversion? { Base62ID.convert(input, prefix: prefix) }
    private var isEmpty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var output: String? {
        switch conversion {
        case .encoded(let id): id
        case .decoded(let decoded): decoded.uuid.uuidString.lowercased()
        case nil: nil
        }
    }

    private var encoding: Bool {
        if case .encoded = conversion { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("输入")
                    TextField("输入", text: $input, prompt: Text("UUID 或 scope-…"))
                        .labelsHidden()
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(copy)
                        .onChange(of: input) { copyTime = nil }
                }
                if encoding {
                    GridRow {
                        fieldLabel("前缀")
                        prefixField
                    }
                }
                if !isEmpty {
                    GridRow {
                        fieldLabel("结果")
                        result
                    }
                }
            }
        }
        .padding(14)
        .modifier(SessionGroupSurface())
        .task(id: copyTime) {
            guard copyTime != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                copyTime = nil
            } catch {}
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "number")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("ID 转换")
                    .font(.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("粘贴 UUID 生成 robot 短 ID，粘贴短 ID 还原 UUID")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    private var prefixField: some View {
        HStack(spacing: 6) {
            TextField("前缀", text: $prefix, prompt: Text("不加前缀"))
                .labelsHidden()
                .font(.system(size: 12, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)
                .onChange(of: prefix) { copyTime = nil }
            Menu("常用前缀") {
                ForEach(Base62ID.knownPrefixes, id: \.self) { name in
                    Button(name) { prefix = name }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选一个 robot 的前缀")
        }
    }

    @ViewBuilder private var result: some View {
        if let output {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: output)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                    if case .decoded(let decoded) = conversion, let found = decoded.prefix {
                        Text("前缀 \(found)")
                            .font(.rowMeta)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
                Button(action: copy) {
                    Label(copyTime == nil ? "复制" : "已复制", systemImage: copyTime == nil ? "doc.on.doc" : "checkmark")
                        .fixedSize()
                }
                .buttonStyle(.bordered)
                .help("复制结果（在输入框按回车也可以）")
            }
        } else {
            InlineError("不是 UUID，也不是 robot 短 ID")
        }
    }

    private func copy() {
        guard let output else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(output, forType: .string) { copyTime = .now }
    }
}
