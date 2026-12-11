import AppKit
import BellCore
import BellSupport
import BellUI
import SwiftUI

struct ConnectionDiagnostics: View {
    let model: SettingsModel
    let store: SessionStore
    let openNotifications: () -> Void
    let openPermissions: () -> Void

    private enum CLIStatus {
        case checking, missing, failed, incomplete, ready

        var title: String {
            switch self {
            case .checking: "正在检查…"
            case .missing: "找不到 Claude Code"
            case .failed: "无法读取会话列表"
            case .incomplete: "部分会话记录无法读取"
            case .ready: "可以读取会话列表"
            }
        }
    }

    @ViewState private var cli = CLIStatus.checking
    @ViewState private var refreshID = 0
    @ViewState private var testingNotice = false
    @ViewState private var testingJump = false
    @AppStorage(Notifier.Key.system) private var systemNotices = true
    @ViewState private var noticeResult: String?
    @ViewState private var jumpResult: String?
    /// Where each tool was found; nil until the first check is done.
    @ViewState private var tools: [CommandLineTool: String]?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section { SettingsPaneHeader(.diagnostics) }
                Section("Claude Code") {
                    LabeledContent(cli.title) {
                        if cli == .missing || cli == .failed {
                            Button("选择 Claude…") { ClaudePicker.choose(store: store) }
                        }
                    }
                    LabeledContent {
                        if !store.hooks.isReady {
                            HStack(spacing: 8) {
                                HookChangesButton()
                                Button(store.hooks.connection == .notConnected ? "连接" : "重新连接") {
                                    store.hooks.connect()
                                }
                            }
                        }
                    } label: {
                        Text("会话事件")
                        Text(hookStatus)
                    }
                }
                Section("命令行工具") {
                    ForEach(CommandLineTool.allCases, id: \.self) { tool in
                        LabeledContent {
                            if let tools, tools[tool] == nil {
                                let commands = tool.setupCommands(installed: false)
                                HStack(alignment: .top, spacing: 6) {
                                    Text(commands).font(.toolCode).textSelection(.enabled)
                                    CopyReportButton(report: commands, compact: true, prefixed: false)
                                }
                            }
                        } label: {
                            Text(tool.name)
                            Text(toolStatus(tool))
                        }
                    }
                }
                Section("终端定位") {
                    LabeledContent {
                        terminalAction
                    } label: {
                        Text("回到会话")
                        Text(jumpResult ?? terminalStatus)
                    }
                }
                Section("macOS 权限") {
                    LabeledContent {
                        notificationAction
                    } label: {
                        Text("系统通知")
                        Text(noticeResult ?? notificationStatus)
                    }
                    LabeledContent {
                        if !model.accessibilityAllowed {
                            Button(SettingsAction.showPermissions, action: openPermissions)
                        }
                    } label: {
                        Text("辅助功能")
                        Text(model.accessibilityAllowed
                             ? "已允许，可以高亮跳回的分屏"
                             : "没有允许，不会为跳回的分屏绘制高亮")
                    }
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("重新检查") {
                    noticeResult = nil
                    jumpResult = nil
                    store.pollNow()
                    refreshID &+= 1
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .task(id: refreshID) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID &+= 1
        }
        .onChange(of: store.claude) { _, _ in refreshID &+= 1 }
    }

    @ViewBuilder private var terminalAction: some View {
        let app = TerminalApp.current
        if (model.outdatedTerminals[app] != nil || !model.installedTerminals.contains(app)),
           let page = app.downloadPage {
            Link(model.installedTerminals.contains(app) ? "更新" : "下载", destination: page)
        } else if model.automation[app] == .denied {
            Button(SettingsAction.showPermissions, action: openPermissions)
        } else if let live = store.liveSessions.max(by: { $0.stateSince < $1.stateSince }) {
            Button("测试跳转") { testJump(live) }
                .disabled(testingJump)
        }
    }

    private var hookStatus: String {
        if let problem = store.hooks.problem ?? store.hooks.listenerProblem { return problem }
        guard store.hooks.isReady else {
            return store.hooks.connection == .stale ? "连接已失效，请重新连接" : "尚未连接会话事件"
        }
        if let time = store.hooks.lastEventAt {
            return HookController.lastEventText(time)
        }
        return "已监听，请在 Claude 会话发一条消息来验证"
    }

    private var notificationStatus: String {
        switch store.notifier.permission {
        case .allowed:
            if !systemNotices { return "\(AppBrand.displayName) 的系统通知开关已关闭" }
            return store.notifier.systemChannelAvailable
                ? "已启用，测试只检查系统通知"
                : "macOS 没有启用可见的通知位置"
        case .notAsked: return "允许后可发送测试通知"
        case .denied: return "系统通知未开启"
        case .unknown: return "正在检查权限…"
        }
    }

    @ViewBuilder private var notificationAction: some View {
        switch store.notifier.permission {
        case .allowed where !systemNotices:
            Button(SettingsAction.showNotifications, action: openNotifications)
        // What macOS refuses is explained on 权限; here it is a status and the way there.
        case .allowed where !store.notifier.systemChannelAvailable:
            Button(SettingsAction.showPermissions, action: openPermissions)
        case .allowed:
            Button("发送测试通知") {
                testingNotice = true
                noticeResult = nil
                Task {
                    let sent = await store.notifier.sendTestNotification()
                    noticeResult = sent ? "已交给 macOS，没看到横幅时可查看通知中心" : "发送失败，请检查通知权限"
                    testingNotice = false
                }
            }
            .disabled(testingNotice)
        case .notAsked:
            Button(SettingsAction.allowNotifications) { Task { await store.notifier.requestPermission() } }
        case .denied:
            Button(SettingsAction.showPermissions, action: openPermissions)
        case .unknown:
            EmptyView()
        }
    }

    private var terminalStatus: String {
        let app = TerminalApp.current
        guard model.installedTerminals.contains(app) else { return "\(app.title) 未安装，可在通用设置里切换" }
        if let version = model.outdatedTerminals[app] { return "\(app.outdatedNote(version))，请先更新" }
        switch model.automation[app] ?? .targetNotRunning {
        case .allowed: return "已允许控制 \(app.title)，打开 Claude 会话后可测试跳转"
        case .denied: return "没有允许控制 \(app.title)，跳回时无法定位"
        case .notAsked: return "首次跳转到 \(app.title) 时，macOS 会询问权限"
        case .targetNotRunning: return "\(app.title) 当前未运行，打开 Claude 会话后可测试"
        }
    }

    private func toolStatus(_ tool: CommandLineTool) -> String {
        guard let tools else { return "正在检查…" }
        guard let path = tools[tool] else { return "没找到。\(tool.purpose)" }
        return "已找到 \(path)。\(tool.purpose)"
    }

    private func refresh() async {
        cli = .checking
        model.refresh()
        store.hooks.refresh()
        var found: [CommandLineTool: String] = [:]
        for tool in CommandLineTool.allCases {
            if let url = await tool.locate() { found[tool] = url.path }
        }
        guard !Task.isCancelled else { return }
        tools = found
        await store.notifier.refresh()
        guard !Task.isCancelled else { return }
        guard case .ready(let executable) = store.claude else {
            cli = store.claude == .notFound ? .missing : .checking
            return
        }
        do {
            let snapshot = try await ClaudeCLI.snapshot(executable: executable)
            guard !Task.isCancelled else { return }
            cli = snapshot.isComplete ? .ready : .incomplete
        } catch {
            if !Task.isCancelled { cli = .failed }
        }
    }

    private func testJump(_ session: Session) {
        testingJump = true
        jumpResult = nil
        Task {
            switch await TerminalJumper.jump(to: session, beforePrompt: {}) {
            case .focusedTerminal: jumpResult = "已定位到会话所在的标签页或分屏"
            case .appOnly: jumpResult = "找到了终端应用，无法定位到具体会话"
            case .notFound: jumpResult = "找不到此会话对应的终端"
            }
            testingJump = false
            model.refresh()
        }
    }
}

/// What connecting changes in ~/.claude/settings.json, beside the buttons that change it.
struct HookChangesButton: View {
    @ViewState private var explaining = false

    var body: some View {
        Button("连接说明…") { explaining = true }
            .buttonStyle(.link)
            .alert("连接 Claude Code 会改动什么", isPresented: $explaining) {
                Button("好", role: .cancel) {}
            } message: {
                Text(HookController.changesExplained)
            }
    }
}
