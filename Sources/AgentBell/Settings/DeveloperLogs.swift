import AppKit
import BellCore
import BellSupport
import BellUI
import SwiftUI
import UniformTypeIdentifiers

/// Settings › About › 开发者: the last week's log, to look at or hand over. It holds
/// event kinds and errors, never prompts, replies or session titles (DESIGN.md §5).
enum LogReader {
    /// Enough to cover a reproduced problem without the viewer crawling.
    static let maxLines = 3000

    /// Off the main thread: the files can hold a few megabytes.
    static func read() async -> [DiagnosticReport.Line] {
        await Task.detached(priority: .userInitiated) { LogStore.shared.read(limit: maxLines) }.value
    }
}

@MainActor
enum DeveloperLogs {
    static let modeKey = "developer.mode"

    /// Asks where to save the report, then shows it in Finder.
    static func export(model: SettingsModel, store: SessionStore) async {
        model.refresh()
        await store.notifier.refresh()
        let text = DiagnosticReport.render(appName: AppBrand.displayName,
                                           environment: environment(model: model, store: store),
                                           lines: await LogReader.read(), generatedAt: Date())

        let panel = NSSavePanel()
        panel.title = "导出日志"
        panel.nameFieldStringValue = DiagnosticReport.fileName(appName: AppBrand.displayName, at: Date())
        panel.allowedContentTypes = [.plainText]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            let alert = NSAlert()
            alert.messageText = "日志没能保存"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// What usually decides a support question: versions, the terminals and whether
    /// AgentBell may control them, and the hook connection.
    static func environment(model: SettingsModel, store: SessionStore) -> [(String, String)] {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "开发版"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        let hooks = store.hooks
        let hookState = ["\(hooks.connection)", hooks.isReady ? "ready" : "not ready", hooks.problem, hooks.listenerProblem]
            .compactMap { $0 }
            .joined(separator: " · ")
        let base: [(String, String)] = [
            (AppBrand.displayName, "\(version) (\(build))"),
            ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
            ("claude", claudeState(store.claude)),
            ("会话事件", hookState),
            ("通知权限", "\(store.notifier.permission)"),
            ("辅助功能", model.accessibilityAllowed ? "已允许" : "未允许"),
            ("新会话终端", TerminalApp.current.title),
        ]
        return base + TerminalApp.allCases.map { ($0.title, terminalState($0, model: model)) }
    }

    private static func claudeState(_ state: SessionStore.ClaudeState) -> String {
        switch state {
        case .locating: return "查找中"
        case .notFound: return "没找到"
        case .ready(let url):
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
        }
    }

    private static func terminalState(_ app: TerminalApp, model: SettingsModel) -> String {
        guard model.installedTerminals.contains(app),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
        else { return "未安装" }
        let version = Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "版本未知"
        let permission = switch model.automation[app] ?? .targetNotRunning {
        case .allowed: "已允许"
        case .denied: "已拒绝"
        case .notAsked: "还没询问"
        case .targetNotRunning: "没在运行，授权未知"
        }
        return "\(version) · \(permission)"
    }
}

/// The last week's log, newest at the bottom, with the same lines the export writes.
struct DeveloperLogsView: View {
    let model: SettingsModel
    let store: SessionStore
    /// The settings window's content size: the sheet never hangs off its edges.
    let available: CGSize

    static let preferredSize = CGSize(width: 820, height: 480)

    /// As large as preferred, as small as the window allows, and never smaller than the
    /// window's own minimum, which also covers a size not measured yet.
    static func size(within available: CGSize) -> CGSize {
        CGSize(width: min(preferredSize.width, max(available.width, SettingsWindowController.minContentWidth)),
               height: min(preferredSize.height, max(available.height, SettingsWindowController.minContentHeight)))
    }

    @Environment(\.dismiss) private var dismiss
    @ViewState private var lines: [Row] = []
    @ViewState private var size: Int64 = 0
    @ViewState private var loading = true
    /// The lowest level shown.
    @ViewState private var minimum = LogLevel.debug
    @ViewState private var confirmingClear = false

    private struct Row {
        let text: String
        let level: LogLevel
    }

    private var shown: [Row] { lines.filter { $0.level >= minimum } }
    private var sheetSize: CGSize { Self.size(within: available) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("运行日志").font(.headline)
                Spacer()
                Picker("显示", selection: $minimum) {
                    Text("全部").tag(LogLevel.debug)
                    Text("警告和错误").tag(LogLevel.warning)
                    Text("只看错误").tag(LogLevel.error)
                }
                .labelsHidden()
                .fixedSize()
                Button("刷新") { Task { await load() } }
                    .disabled(loading)
                Button("清空…") { confirmingClear = true }
                    .disabled(loading || lines.isEmpty)
                Button("导出…") { Task { await DeveloperLogs.export(model: model, store: store) } }
            }
            .padding(12)
            Divider()
            content
            Divider()
            HStack(spacing: 8) {
                Text(loading ? "正在读取…" : "最近 \(LogLimits.standard.keepDays) 天 · \(lines.count) 条 · \(size.formatted(.byteCount(style: .file)))")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
            .closesOnEscape(dismiss)
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .task { await load() }
        .confirmationDialog("清空运行日志？", isPresented: $confirmingClear) {
            Button("清空", role: .destructive) {
                LogStore.shared.clear()
                Task { await load() }
            }
        } message: {
            Text("删除最近 \(LogLimits.standard.keepDays) 天的日志文件。之后发生的事照常记录。")
        }
    }

    @ViewBuilder private var content: some View {
        if !loading && shown.isEmpty {
            placeholder(minimum == .debug ? "还没有日志" : minimum == .warning ? "没有警告和错误" : "没有错误")
        } else {
            let rows = shown
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows.indices, id: \.self) { index in
                            Text(rows[index].text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Self.color(rows[index].level))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                }
                // Opens at the newest line; a short log still starts at the top.
                .onAppear { proxy.scrollTo(rows.indices.last, anchor: .bottom) }
                .onChange(of: rows.count) { proxy.scrollTo(rows.indices.last, anchor: .bottom) }
            }
        }
    }

    private static func color(_ level: LogLevel) -> Color {
        switch level {
        case .error: .bellRed
        case .warning: .amberText
        case .info: .primary
        case .debug: .secondary
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        loading = true
        let read = await LogReader.read()
        lines = zip(read, DiagnosticReport.format(read)).map { Row(text: $1, level: LogLevel(rawValue: $0.level) ?? .info) }
        size = await Task.detached { LogStore.shared.size() }.value
        loading = false
    }
}
