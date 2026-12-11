import BellCore
import BellSupport
import BellUI
import SwiftUI

/// Settings › 工作流, first: reviews, summaries and weekly reports run `claude -p` from
/// here, without the terminal's `.zshrc`. Shows which proxy they use and lets the user set
/// one; an address that is not a proxy is never saved. Saved on Return or on leaving the
/// field, not on each key: typing 7890 would first save `127.0.0.1:7`.
struct BackgroundProxySettings: View {
    let store: SessionStore

    @ViewState private var typed = UserDefaults.standard.string(forKey: ClaudeProxy.defaultsKey) ?? ""
    @AppStorage(ClaudeProxy.defaultsKey) private var savedProxy = ""
    /// Read from the login shell on appearing; nil while reading.
    @ViewState private var shellProxy: [String: String]?
    @ViewState private var testing = false
    @ViewState private var result: String?
    @ViewState private var revision = 0
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Section {
            LabeledContent {
                Button("测试连接") { test() }
                    .disabled(testing || shellProxy == nil || claudeExecutable == nil)
            } label: {
                Text("后台任务的代理")
                Text(result ?? status)
            }
            .task { shellProxy = await LoginShell.proxyVariables() }
            LabeledContent("代理地址") {
                TextField("代理地址", text: $typed, prompt: Text(prompt))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .focused($fieldFocused)
                    .onSubmit(commit)
            }
            .onChange(of: fieldFocused) { _, focused in
                if !focused { commit() }
            }
            .onDisappear(perform: commit)
            // Said once the address is left, not while it is still being typed.
            if !fieldFocused && ClaudeProxy.storable(typed) == nil {
                InlineError("代理地址格式不对，要带端口，例如 127.0.0.1:7890。改好前仍用上一个地址")
            }
        } header: {
            Text("网络")
        } footer: {
            Text("审查、小结和周报在后台运行 Claude Code，读不到终端里的代理。没检测到时在这里填写，例如 http://127.0.0.1:7890。各个工具走不走代理，在工作台的「网络」页看。")
        }
    }

    private var proxy: ClaudeProxy.Resolved? {
        shellProxy.map { ClaudeProxy.resolve(typed: savedProxy, shell: $0, app: ProcessInfo.processInfo.environment) }
    }

    private var status: String {
        guard let proxy else { return "正在读取终端里的代理…" }
        guard let address = proxy.address else { return "终端配置里没有代理，后台任务会直连" }
        let displayAddress = Self.displayAddress(address)
        switch proxy.source {
        case .settings: return "使用这里填写的 \(displayAddress)"
        case .loginShell: return "已从终端配置读到 \(displayAddress)"
        case .app, nil: return "使用启动时带来的 \(displayAddress)"
        }
    }

    /// Shows what is used when the field is left empty.
    private var prompt: String {
        guard let shellProxy else { return "" }
        let address = ClaudeProxy.resolve(typed: "", shell: shellProxy, app: ProcessInfo.processInfo.environment).address
        return address.map(Self.displayAddress) ?? "http://127.0.0.1:7890"
    }

    private var claudeExecutable: URL? {
        if case .ready(let executable) = store.claude { return executable }
        return nil
    }

    private static func displayAddress(_ address: String) -> String {
        guard var components = URLComponents(string: address), components.host != nil else { return "已配置的地址" }
        components.user = nil
        components.password = nil
        return components.string ?? "已配置的地址"
    }

    /// The address to save when the field is left with `typed` in it; nil when nothing changes.
    static func change(typed: String, saved: String) -> String? {
        ClaudeProxy.storable(typed).flatMap { $0 == saved ? nil : $0 }
    }

    private func commit() {
        guard let value = Self.change(typed: typed, saved: savedProxy) else { return }
        savedProxy = value
        reset()
    }

    private func reset() {
        revision &+= 1
        result = nil
        testing = false
    }

    private func test() {
        // A button click leaves the field focused, so what is typed is saved first.
        commit()
        guard let claude = claudeExecutable, let proxy else { return }
        revision &+= 1
        let current = revision
        testing = true
        result = "正在连接…"
        Task {
            let outcome = await ClaudeProxy.check(claude: claude, proxy: proxy)
            guard current == revision else { return }
            switch outcome {
            case .reachable: result = "连接正常，后台任务可以用"
            case .blocked: result = proxy.address == nil
                ? "被 Anthropic 按地区拦下了，请填写代理后再试"
                : "走当前代理仍被按地区拦下，换个代理节点再试"
            case .failed(let message): result = message
            }
            testing = false
        }
    }
}
