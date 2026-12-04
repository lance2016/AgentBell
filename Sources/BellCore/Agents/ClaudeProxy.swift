import Foundation

/// The proxy AgentBell's own `claude -p` runs go through. An app opened from the Dock or
/// relaunched by an update lacks the variables a terminal gets from `.zshrc`, and `claude`
/// ignores the macOS system proxy, so such a run goes out directly and may be refused by
/// region. A proxy typed in settings wins; then the login shell's; then this process's own.
public enum ClaudeProxy {
    /// A proxy address typed in settings; empty for none.
    public static let defaultsKey = "claudeProxy"

    public enum Source: String, Sendable, Equatable {
        case settings, loginShell, app
    }

    public struct Resolved: Sendable, Equatable {
        public let variables: [String: String]
        /// Nil when no proxy was found anywhere.
        public let source: Source?

        /// The address to show: the https proxy first, as that is what reaches the API.
        public var address: String? {
            ["https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY", "all_proxy", "ALL_PROXY"]
                .lazy.compactMap { variables[$0] }.first
        }
    }

    static let names = ["https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY",
                        "all_proxy", "ALL_PROXY", "no_proxy", "NO_PROXY"]

    /// `typed` as a proxy URL, `http://` assumed when no scheme is given; nil unless it
    /// names a host and a port.
    public static func normalized(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "http://" + trimmed
        guard let parts = URLComponents(string: candidate), parts.host?.isEmpty == false, parts.port != nil
        else { return nil }
        return candidate
    }

    /// What settings keeps for `typed`: trimmed, empty for no proxy. Nil when it is not a
    /// proxy, which is then not saved.
    public static func storable(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || normalized(trimmed) != nil ? trimmed : nil
    }

    /// Reads the setting and the login shell now: `.zshrc` may set a proxy only while the
    /// proxy app runs.
    public static func resolve() async -> Resolved {
        resolve(typed: UserDefaults.standard.string(forKey: defaultsKey) ?? "",
                shell: await LoginShell.proxyVariables(), app: ProcessInfo.processInfo.environment)
    }

    /// A typed address that is not a valid proxy is passed over, as if empty.
    public static func resolve(typed: String, shell: [String: String], app: [String: String]) -> Resolved {
        if let address = normalized(typed) {
            let variables = ["https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY"]
                .reduce(into: [String: String]()) { $0[$1] = address }
            return Resolved(variables: variables, source: .settings)
        }
        let fromShell = proxies(in: shell)
        if !fromShell.isEmpty { return Resolved(variables: fromShell, source: .loginShell) }
        let fromApp = proxies(in: app)
        return Resolved(variables: fromApp, source: fromApp.isEmpty ? nil : .app)
    }

    /// The proxy variables in `environment`; none when it sets only `no_proxy`.
    static func proxies(in environment: [String: String]) -> [String: String] {
        let found = environment.filter { names.contains($0.key) && !$0.value.isEmpty }
        return found.keys.contains { !$0.lowercased().hasPrefix("no_") } ? found : [:]
    }

    /// The environment for `claude`, with the resolved proxy in place of this process's.
    static func environment(for claude: URL, proxy: Resolved) -> [String: String] {
        ClaudeCLI.environment(for: claude)
            .filter { !names.contains($0.key) }
            .merging(proxy.variables) { $1 }
    }

    // MARK: - Blocked by region

    static var blockedMessage: String {
        let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "麦麦"
        return "请求没到 Anthropic 就被拦下了：出口网络所在地区不受支持，\(app)可能没走代理。"
            + "到「设置 › 工作流」查看后台任务的代理并测试连接。"
    }

    static func isRegionBlocked(_ text: some StringProtocol) -> Bool {
        text.contains("Request blocked before it reached Anthropic")
    }

    // MARK: - Connection check

    public enum Check: Sendable, Equatable {
        case reachable
        case blocked
        case failed(String)
    }

    /// One short `claude -p` with `proxy`, to see whether a background run would get through.
    public static func check(claude: URL, proxy: Resolved) async -> Check {
        // The prompt goes first: `--disallowedTools` takes every argument after it.
        let arguments = ["Reply with OK"] + BackgroundClaude.arguments(tools: [], model: .recommended)
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                claude, arguments: arguments, environment: environment(for: claude, proxy: proxy),
                timeout: 60, currentDirectory: FileManager.default.temporaryDirectory
            )
        } catch ProcessRunnerError.timedOut {
            return .failed("一分钟内没有回应，检查代理是否在运行。")
        } catch {
            return .failed(error.localizedDescription)
        }
        if isRegionBlocked(String(decoding: output.standardOutput, as: UTF8.self) + output.standardError) {
            return .blocked
        }
        do {
            _ = try BackgroundClaude.answer(from: output)
            return .reachable
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
