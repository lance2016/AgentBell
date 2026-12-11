import BellCore
import BellUI
import Darwin
import SwiftUI

/// Which of the user's processes listen on which TCP port. Dev servers and databases
/// show first; chat apps and system helpers wait behind one line. Typing a port answers
/// "is 8080 free" directly, and a process can be stopped after confirming.
struct PortUsageCard: View {
    @State private var filter = ""
    @State private var processes: [PortUsage.Process] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var failure: String?
    /// A stop that failed; the list stays.
    @State private var stopFailure: String?
    /// What came of the last stop that went through.
    @State private var stopNote: String?
    @State private var stopping: PortUsage.Process?
    @State private var showOthers = false
    @State private var hovered: Int32?
    /// Each process's executable when the list was read, so a stop can tell whether the
    /// PID still belongs to it.
    @State private var paths: [Int32: String] = [:]

    private var term: String { filter.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "端口占用", symbol: "cable.connector") {
                Button(loading ? "读取中…" : "刷新") { Task { await load() } }
                    .buttonStyle(.bordered)
                    .disabled(loading)
                    .fixedSize()
            }
            TextField("端口或进程名", text: $filter, prompt: Text("端口或进程名"))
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
                            presenting: stopping) { process in
            Button("结束进程", role: .destructive) { stop(process) }
            Button("取消", role: .cancel) {}
        } message: { process in
            Text("会给它发送结束信号，它没保存的数据可能会丢。它正在占用端口 \(Self.portList(process.ports, limit: .max))。")
        }
    }

    @ViewBuilder private var content: some View {
        if let stopFailure {
            InlineError(stopFailure)
        }
        if let stopNote {
            note(stopNote)
        }
        if let failure {
            InlineError(failure)
        } else if !loaded {
            Text("正在读取…").font(.rowDetail).foregroundStyle(.secondary)
        } else if !term.isEmpty {
            searchResult
        } else if processes.isEmpty {
            note("没有进程在监听 TCP 端口")
        } else {
            overview
        }
    }

    /// What was asked for: a port that nobody holds is said to be free.
    @ViewBuilder private var searchResult: some View {
        let found = processes.filter { $0.matches(term) }
        if let port = UInt16(term), port > 0, !processes.contains(where: { $0.ports.contains(port) }) {
            note("端口 \(port) 空闲，你的进程都没占用它")
        } else if found.isEmpty {
            note("没有进程名或端口是「\(term)」的")
        }
        if !found.isEmpty { list(found) }
    }

    /// Dev processes, then everything else folded into one line that names a few.
    @ViewBuilder private var overview: some View {
        let development = processes.filter(\.isDevelopment)
        let others = processes.filter { !$0.isDevelopment }
        if development.isEmpty {
            note("没有开发相关的进程在监听端口")
        } else {
            list(development)
        }
        if !others.isEmpty {
            Button {
                showOthers.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(othersTitle(others))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(showOthers ? 90 : 0))
                        .imageScale(.small)
                }
            }
            .buttonStyle(.borderless)
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .accessibilityLabel(showOthers ? "收起其他应用" : "展开其他应用，共 \(others.count) 个")
            if showOthers { list(others) }
        }
    }

    private func othersTitle(_ others: [PortUsage.Process]) -> String {
        var names: [String] = []
        for process in others where !names.contains(process.command) { names.append(process.command) }
        let shown = names.prefix(3).joined(separator: "、") + (names.count > 3 ? "…" : "")
        return "其他应用 \(others.count) 个：\(shown)"
    }

    private func list(_ shown: [PortUsage.Process]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(shown) { process in row(process) }
        }
    }

    private func row(_ process: PortUsage.Process) -> some View {
        let canStop = process.pid != getpid()
        let ports = term.isEmpty ? process.ports
            : process.ports.filter { PortUsage.port($0, startsWith: term) } + process.ports.filter { !PortUsage.port($0, startsWith: term) }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: Self.portList(ports, limit: 2))
                .font(.toolCode)
                .lineLimit(1)
                .frame(width: 104, alignment: .leading)
            Text(process.command)
                .font(.rowDetail)
                .lineLimit(1)
                .layoutPriority(1)
            Text(verbatim: "PID \(process.pid)")
                .font(.rowMeta.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if process.isExposed {
                Text("局域网可访问")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(BellLayout.hairline))
                    .fixedSize()
                    .help("监听在所有网卡上，同一局域网里的其他电脑也能连进来")
            }
            Spacer(minLength: 0)
            if canStop {
                // Shown on hover, or on what was searched for: a stop is rare, and a column
                // of them reads as noise, but a port looked up is often one to free.
                let shown = hovered == process.pid || !term.isEmpty
                Button("结束") { ask(process) }
                    .buttonStyle(.borderless)
                    .font(.rowDetail)
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(shown)
                    .focusable(shown)
                    .accessibilityHidden(true)
                    .help("结束这个进程，释放它占用的端口")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = process.pid } else if hovered == process.pid { hovered = nil }
        }
        .contextMenu {
            if canStop {
                Button("结束 \(process.command)…") { ask(process) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("端口 \(Self.portList(process.ports, limit: .max))，\(process.command)，PID \(process.pid)\(process.isExposed ? "，局域网可访问" : "")")
        .accessibilityActions {
            if canStop {
                Button("结束 \(process.command)") { ask(process) }
            }
        }
    }

    /// The dialog takes the pointer, so the row would never hear it leave.
    private func ask(_ process: PortUsage.Process) {
        hovered = nil
        stopping = process
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.rowDetail).foregroundStyle(.secondary)
    }

    /// `14013 14016 +3`: the first few, then how many more.
    static func portList(_ ports: [UInt16], limit: Int) -> String {
        let head = ports.prefix(limit).map(String.init).joined(separator: " ")
        return ports.count > limit ? head + " +\(ports.count - limit)" : head
    }

    private func load() async {
        loading = true
        stopNote = nil
        defer { loading = false }
        switch await PortUsage.list() {
        case .success(let found):
            var read: [Int32: String] = [:]
            for pid in Set(found.map(\.pid)) { read[pid] = Self.path(of: pid) }
            paths = read
            processes = PortUsage.processes(found) { PortUsage.displayName(command: $0.command, path: read[$0.pid]) }
            failure = nil
        case .failure(.timedOut):
            failure = "lsof 10 秒没有返回"
        case .failure(.launchFailed(let reason)):
            failure = "运行 lsof 失败：\(reason)"
        }
        loaded = true
    }

    private static func path(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    private func stop(_ process: PortUsage.Process) {
        stopFailure = nil
        stopNote = nil
        // The list may be old: if the PID now runs another program, the one listed is gone.
        if Self.path(of: process.pid) != paths[process.pid] {
            stopFailure = "\(process.command) 已经退出了"
            Task { await load() }
            return
        }
        if Darwin.kill(process.pid, SIGTERM) != 0 {
            let message = errno == ESRCH ? "\(process.command) 已经退出了" : "结束失败：" + String(cString: strerror(errno))
            stopFailure = message
            AccessibilityNotification.Announcement(message).post()
            Task { await load() }
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await load()
            let ports = Self.portList(process.ports, limit: .max)
            let message = processes.contains { $0.pid == process.pid }
                ? "已让 \(process.command) 结束，它还没退出，端口 \(ports) 仍被占用。稍后点「刷新」再看"
                : "已结束 \(process.command)，端口 \(ports) 空出来了"
            stopNote = message
            AccessibilityNotification.Announcement(message).post()
        }
    }
}
