import AppKit
import BellCore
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
    @AppStorage(ClaudeProxy.defaultsKey) private var typedProxy = ""
    /// Read from the login shell on each check; nil while reading.
    @ViewState private var shellProxy: [String: String]?
    @ViewState private var testingNetwork = false
    @ViewState private var networkResult: String?
    @ViewState private var networkRevision = 0

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text("在这里检查 Claude Code、会话监听、终端定位、macOS 权限和后台网络。连接测试只在点按钮后运行。")
                        .foregroundStyle(.secondary)
                }
                Section("Claude Code") {
                    LabeledContent(cli.title) {
                        if cli == .missing || cli == .failed {
                            Button("选择 Claude…") { ClaudePicker.choose(store: store) }
                        }
                    }
                    LabeledContent {
                        if !store.hooks.isReady {
                            Button(store.hooks.connection == .notConnected ? "连接" : "重新连接") {
                                store.hooks.connect()
                            }
                        }
                    } label: {
                        Text("会话事件")
                        Text(hookStatus)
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
                             ? "已授权，可以高亮跳回的分屏。"
                             : "未授权，不会为跳回的分屏绘制高亮。")
                    }
                }
                networkSection
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("重新检查") {
                    noticeResult = nil
                    jumpResult = nil
                    resetNetworkTest()
                    store.pollNow()
                    refreshID &+= 1
                }
            }
            .padding(14)
        }
        .task(id: refreshID) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID &+= 1
        }
        .onChange(of: store.claude) { _, _ in refreshID &+= 1 }
        .onChange(of: typedProxy) { _, _ in resetNetworkTest() }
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

    // MARK: - Network

    /// Reviews, summaries and weekly reports run `claude -p` from here, without the
    /// terminal's `.zshrc`: show which proxy they use and let the user set one.
    private var networkSection: some View {
        Section {
            LabeledContent {
                Button("测试连接") { testNetwork() }
                    .disabled(testingNetwork || !proxyInputValid || shellProxy == nil || claudeExecutable == nil)
            } label: {
                Text("后台任务的代理")
                Text(networkResult ?? proxyStatus)
            }
            TextField("代理地址", text: $typedProxy, prompt: Text(proxyPrompt))
        } header: {
            Text("网络")
        } footer: {
            Text("评审、小结和周报在后台运行 Claude Code，读不到终端里的代理。没检测到时在这里填写，例如 http://127.0.0.1:7890。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var proxy: ClaudeProxy.Resolved? {
        shellProxy.map { ClaudeProxy.resolve(typed: typedProxy, shell: $0, app: ProcessInfo.processInfo.environment) }
    }

    private var proxyInputValid: Bool {
        let typed = typedProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty || ClaudeProxy.normalized(typed) != nil
    }

    private var proxyStatus: String {
        if !proxyInputValid { return "代理地址格式不对，要带端口，例如 127.0.0.1:7890" }
        guard let proxy else { return "正在读取终端里的代理…" }
        guard let address = proxy.address else { return "终端配置里没有代理，后台任务会直连" }
        let displayAddress = Self.proxyDisplayAddress(address)
        switch proxy.source {
        case .settings: return "使用这里填写的 \(displayAddress)"
        case .loginShell: return "已从终端配置读到 \(displayAddress)"
        case .app, nil: return "使用启动时带来的 \(displayAddress)"
        }
    }

    /// Shows what is used when the field is left empty.
    private var proxyPrompt: String {
        guard let shellProxy else { return "" }
        let address = ClaudeProxy.resolve(typed: "", shell: shellProxy, app: ProcessInfo.processInfo.environment).address
        return address.map(Self.proxyDisplayAddress) ?? "http://127.0.0.1:7890"
    }

    private var claudeExecutable: URL? {
        if case .ready(let executable) = store.claude { return executable }
        return nil
    }

    private static func proxyDisplayAddress(_ address: String) -> String {
        guard var components = URLComponents(string: address), components.host != nil else { return "已配置的地址" }
        components.user = nil
        components.password = nil
        return components.string ?? "已配置的地址"
    }

    private func resetNetworkTest() {
        networkRevision &+= 1
        networkResult = nil
        testingNetwork = false
    }

    private func testNetwork() {
        guard proxyInputValid, let claude = claudeExecutable, let proxy else { return }
        networkRevision &+= 1
        let revision = networkRevision
        testingNetwork = true
        networkResult = "正在连接…"
        Task {
            let result = await ClaudeProxy.check(claude: claude, proxy: proxy)
            guard revision == networkRevision else { return }
            switch result {
            case .reachable: networkResult = "连接正常，后台任务可以用"
            case .blocked: networkResult = proxy.address == nil
                ? "被 Anthropic 按地区拦下了，请填写代理后再试"
                : "走当前代理仍被按地区拦下，换个代理节点再试"
            case .failed(let message): networkResult = message
            }
            testingNetwork = false
        }
    }

    private var hookStatus: String {
        if let problem = store.hooks.problem ?? store.hooks.listenerProblem { return problem }
        guard store.hooks.isReady else {
            return store.hooks.connection == .stale ? "连接已失效，请重新连接" : "尚未连接会话事件"
        }
        if let time = store.hooks.lastEventAt {
            return "上次收到事件 \(time.formatted(date: .abbreviated, time: .standard))"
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
        case .notAsked: return "允许后可发送测试提醒"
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
            Button("发送测试") {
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
        case .allowed: return "\(app.title) 已授权，打开 Claude 会话后可测试跳转"
        case .denied: return "\(app.title) 未获自动化授权，跳回时无法定位"
        case .notAsked: return "首次跳转到 \(app.title) 时，macOS 会询问权限"
        case .targetNotRunning: return "\(app.title) 当前未运行，打开 Claude 会话后可测试"
        }
    }

    private func refresh() async {
        cli = .checking
        model.refresh()
        store.hooks.refresh()
        await store.notifier.refresh()
        shellProxy = nil
        shellProxy = await LoginShell.proxyVariables()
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
