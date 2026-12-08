import BellCore
import SwiftUI

/// A host, IP or URL checked layer by layer from this Mac outwards: the lamps show where
/// it stops, one sentence says why, and every layer keeps the terminal command that
/// checks the same thing.
struct ConnectivityCard: View {
    @AppStorage("network.target") private var input = ""
    @AppStorage("network.port") private var port = ""
    @State private var expanded: Set<NetworkDiagnosis.Layer> = []
    @State private var invalid = false
    private let model = NetworkCheckModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "连通性检查", symbol: "point.3.connected.trianglepath.dotted")
            form
            if invalid {
                InlineError("认不出这个地址：填 IP、域名或网址，端口是 1 到 65535 的数字")
            }
            CardDivider()
            chain
            if let conclusion = model.conclusion {
                Text(conclusion)
                    .font(.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if model.checked == nil {
                Text("从本机开始，依次查网关、DNS、路由、主机和端口，第一个出问题的地方就是卡住的地方")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.steps) { step in
                        row(step)
                    }
                }
            }
        }
        .toolCard()
    }

    private var form: some View {
        HStack(spacing: 8) {
            TextField("目标", text: $input, prompt: Text("IP、域名或网址，如 git.example.com"))
                .labelsHidden()
                .font(.toolCode)
                .textFieldStyle(.roundedBorder)
                .onSubmit(start)
                .onChange(of: input) { invalid = false }
            TextField("端口", text: $port, prompt: Text("端口"))
                .labelsHidden()
                .font(.toolCode)
                .textFieldStyle(.roundedBorder)
                .frame(width: 72)
                .onSubmit(start)
                .onChange(of: port) { invalid = false }
                .help("可以不填；网址会按 http 80、https 443 自动补上")
            if model.isRunning {
                Button("停止", action: model.stop)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(".", modifiers: .command)
                    .help("停止检查（⌘.）")
            } else {
                Button("检查", action: start)
                    .buttonStyle(.borderedProminent)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("开始检查（在输入框按回车也可以）")
            }
        }
    }

    /// The lamps from this Mac to the target, joined by hairlines: the page's one
    /// coloured element. VoiceOver reads the rows below, which say the same and more.
    private var chain: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.steps.enumerated()), id: \.element.id) { index, step in
                if index > 0 {
                    Rectangle()
                        .fill(BellLayout.hairline)
                        .frame(height: 1)
                        .frame(minWidth: 8, maxWidth: .infinity)
                        .padding(.bottom, 18)
                }
                VStack(spacing: 6) {
                    LampView(kind: step.status.lamp)
                    Text(step.layer.title)
                        .font(.rowMeta)
                        .foregroundStyle(step.status == .pending || step.status == .skipped ? .secondary : .primary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }

    private func row(_ step: NetworkDiagnosis.Step) -> some View {
        let open = expanded.contains(step.layer)
        let expandable = step.command != nil || step.detail != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LampView(kind: step.status.lamp)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(step.layer.title)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .leading)
                Text(step.summary.isEmpty ? step.status.label : step.summary)
                    .font(.rowDetail)
                    .foregroundStyle(step.status == .failed ? Color.bellRed : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if expandable {
                    Button {
                        if open { expanded.remove(step.layer) } else { expanded.insert(step.layer) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(open ? "收起命令和输出" : "查看对应的终端命令和输出")
                    .accessibilityLabel(open ? "收起\(step.layer.title)详情" : "展开\(step.layer.title)详情")
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(step.layer.title)，\(step.status.label)，\(step.summary)")
            if open { detail(step) }
        }
    }

    private func detail(_ step: NetworkDiagnosis.Step) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let command = step.command {
                HStack(spacing: 8) {
                    Text(verbatim: "$ " + command)
                        .font(.toolCode)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ToolCopyButton(value: command, label: "命令")
                }
            }
            if let detail = step.detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.toolCode)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        .padding(.leading, 20)
    }

    private func start() {
        guard !model.isRunning, let target = NetworkTarget(input, port: port) else {
            invalid = !model.isRunning && !input.trimmingCharacters(in: .whitespaces).isEmpty
            return
        }
        expanded = []
        model.start(target)
    }
}

extension NetworkDiagnosis.Status {
    var lamp: LampKind {
        switch self {
        case .pending, .skipped: .faint
        case .running: .working
        case .passed: .completed
        case .warning: .waiting
        case .failed: .failed
        }
    }

    var label: String {
        switch self {
        case .pending: "等待"
        case .running: "检查中…"
        case .passed: "通过"
        case .warning: "注意"
        case .failed: "失败"
        case .skipped: "跳过"
        }
    }
}
