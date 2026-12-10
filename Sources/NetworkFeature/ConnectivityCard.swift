import BellCore
import BellUI
import SwiftUI

/// A host, IP or URL checked layer by layer from this Mac outwards: the lamps show where
/// it stops, one sentence says why, and every layer keeps the terminal command that
/// checks the same thing.
struct ConnectivityCard: View {
    @AppStorage("network.target") private var input = ""
    @AppStorage("network.port") private var port = ""
    /// Layers opened or closed by hand. The failed layer starts open, the rest closed.
    @State private var toggled: Set<NetworkDiagnosis.Layer> = []
    @State private var invalid = false
    @State private var showAll = false
    private let model = NetworkCheckModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "连通性检查", symbol: "point.3.connected.trianglepath.dotted") { EmptyView() }
            form
            if invalid {
                InlineError("认不出这个地址：填 IP、域名或网址，端口是 1 到 65535 的数字")
            }
            CardDivider()
            chain
            if let conclusion = model.conclusion {
                conclusionView(conclusion)
            }
            if model.checked == nil {
                Text("从本机开始，依次查网关、DNS、路由、主机和端口，第一个出问题的地方就是卡住的地方")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !model.isRunning {
                details
            }
        }
        .toolCard()
    }

    /// Where it stops, then in a quieter line what that likely means and what to try.
    private func conclusionView(_ conclusion: NetworkDiagnosis.Conclusion) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !model.isRunning {
                StepMark(status: overall)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(conclusion.headline)
                    .font(.rowTitle)
                ForEach(conclusion.notes, id: \.self) { note in
                    Text(note)
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    /// The worst layer decides the lamp next to the conclusion. A port that answers means
    /// the target is reached, whatever ping said; a stopped run decides nothing.
    private var overall: NetworkDiagnosis.Status {
        if model.wasStopped { return .skipped }
        let statuses = model.steps.map(\.status)
        if statuses.contains(.failed) { return .failed }
        if model.steps.contains(where: { $0.layer == .port && $0.status == .passed }) { return .passed }
        if statuses.contains(.warning) { return .warning }
        return statuses.contains(.passed) ? .passed : .skipped
    }

    /// Every layer's line, folded away: the lamps above already say how each went, so
    /// only the layer that failed shows until asked.
    @ViewBuilder private var details: some View {
        let shown = showAll ? model.steps : model.steps.filter { $0.status == .failed }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(shown) { step in
                    row(step)
                }
            }
        }
        Button {
            showAll.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(showAll ? "收起每一层的详情" : "每一层的详情和命令")
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(showAll ? 90 : 0))
                    .imageScale(.small)
            }
        }
        .buttonStyle(.borderless)
        .font(.rowDetail)
        .foregroundStyle(.secondary)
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
                    StepMark(status: step.status)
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
        // The layer where it stopped opens by itself, with its command and output.
        let open = toggled.contains(step.layer) != (step.status == .failed)
        let expandable = step.command != nil || step.detail != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StepMark(status: step.status)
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
                        if toggled.contains(step.layer) { toggled.remove(step.layer) } else { toggled.insert(step.layer) }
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
        toggled = []
        showAll = false
        model.start(target)
    }
}

/// A layer's lamp. A skipped layer gets a dashed ring, so it reads apart from one that
/// has not run yet.
struct StepMark: View {
    let status: NetworkDiagnosis.Status

    var body: some View {
        if status == .skipped {
            Circle()
                .strokeBorder(Color(nsColor: .secondaryLabelColor).opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [2, 1.6]))
                .frame(width: 9, height: 9)
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
        } else {
            LampView(kind: status.lamp)
        }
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
