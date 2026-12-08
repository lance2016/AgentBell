import BellCore
import Darwin
import SwiftUI

/// Which of the user's processes listen on which TCP port, filtered by a port typed in,
/// with a way to stop one after confirming.
struct PortUsageCard: View {
    @State private var filter = ""
    @State private var listeners: [PortUsage.Listener] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var failure: String?
    /// A stop that failed; the list stays.
    @State private var stopFailure: String?
    @State private var stopping: PortUsage.Listener?

    private var shown: [PortUsage.Listener] {
        let term = filter.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return listeners }
        return listeners.filter { String($0.port).hasPrefix(term) || $0.command.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                WorkspaceSectionTitle(title: "端口占用", symbol: "cable.connector")
                Button(loading ? "读取中…" : "刷新") { Task { await load() } }
                    .buttonStyle(.bordered)
                    .disabled(loading)
                    .fixedSize()
            }
            TextField("端口或进程名", text: $filter, prompt: Text("端口或进程名，如 8080；不填列出全部"))
                .labelsHidden()
                .font(.toolCode)
                .textFieldStyle(.roundedBorder)
            CardDivider()
            content
            Text("只列出你自己启动的进程；系统和其他用户的进程要 sudo \(PortUsage.command) 才看得到")
                .font(.rowMeta)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toolCard()
        .task { if !loaded { await load() } }
        .confirmationDialog(stopping.map { "结束 \($0.command)（PID \($0.pid)）？" } ?? "",
                            isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
                            presenting: stopping) { listener in
            Button("结束进程", role: .destructive) { stop(listener) }
            Button("取消", role: .cancel) {}
        } message: { listener in
            Text("会给它发送结束信号，它没保存的数据可能会丢。它正在占用端口 \(listener.port)。")
        }
    }

    @ViewBuilder private var content: some View {
        if let stopFailure {
            InlineError(stopFailure)
        }
        if let failure {
            InlineError(failure)
        } else if !loaded {
            Text("正在读取…").font(.rowDetail).foregroundStyle(.secondary)
        } else if shown.isEmpty {
            Text(filter.isEmpty ? "没有进程在监听 TCP 端口" : "没有进程在监听「\(filter)」")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(shown) { listener in
                    GridRow {
                        Text(verbatim: String(listener.port))
                            .font(.toolCode)
                            .gridColumnAlignment(.trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(listener.command).font(.rowDetail).lineLimit(1)
                            Text(verbatim: "PID \(listener.pid) · \(listener.reach)")
                                .font(.rowMeta)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if listener.pid != getpid() {
                            Button("结束") { stopping = listener }
                                .buttonStyle(.borderless)
                                .font(.rowDetail)
                                .help("结束这个进程，释放端口 \(listener.port)")
                                .accessibilityLabel("结束 \(listener.command)，PID \(listener.pid)")
                        } else {
                            Color.clear.frame(width: 1, height: 1)
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        switch await PortUsage.list() {
        case .success(let found):
            listeners = found
            failure = nil
        case .failure(.timedOut):
            failure = "lsof 10 秒没有返回"
        case .failure(.launchFailed(let reason)):
            failure = "运行 lsof 失败：\(reason)"
        }
        loaded = true
    }

    private func stop(_ listener: PortUsage.Listener) {
        stopFailure = nil
        if Darwin.kill(listener.pid, SIGTERM) != 0 {
            let message = errno == ESRCH ? "\(listener.command) 已经退出了" : "结束失败：" + String(cString: strerror(errno))
            stopFailure = message
            AccessibilityNotification.Announcement(message).post()
            Task { await load() }
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await load()
        }
    }
}
