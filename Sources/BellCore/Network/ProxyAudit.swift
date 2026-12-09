import Foundation

/// Which way each developer tool reaches the internet. Every tool reads its own proxy
/// setting: the system proxy for apps, environment variables for terminal commands, git's
/// own config for HTTPS remotes, and `~/.ssh/config` for SSH remotes, which ignores the
/// variables altogether. So "the proxy is on" says little about a slow `git pull`.
public enum ProxyAudit {
    public struct Endpoint: Sendable, Equatable, Hashable {
        public let host: String
        public let port: Int
        /// A SOCKS proxy rather than an HTTP one: speed tests and SSH reach it differently.
        public let isSocks: Bool
        public var label: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }

        public init(host: String, port: Int, isSocks: Bool = false) {
            self.host = host
            self.port = port
            self.isSocks = isSocks
        }

        /// `http://127.0.0.1:7890`, `socks5://host:1080` or a bare `host:port`.
        public init?(url text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let candidate = trimmed.contains("://") ? trimmed : "http://" + trimmed
            guard let parts = URLComponents(string: candidate), let host = parts.host, !host.isEmpty else { return nil }
            let socks = parts.scheme?.lowercased().hasPrefix("socks") == true
            self.init(host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                      port: parts.port ?? (socks ? 1080 : 80), isSocks: socks)
        }

        /// A proxy URL as safe to show: any user name and password taken out.
        public static func display(_ text: String) -> String {
            guard var parts = URLComponents(string: text), parts.user != nil || parts.password != nil else { return text }
            parts.user = nil
            parts.password = nil
            return parts.string ?? text
        }

        public var isLocal: Bool { host == "127.0.0.1" || host == "localhost" || host == "::1" }
    }

    /// macOS's proxy settings, as `scutil --proxy` prints them.
    public struct SystemProxy: Sendable, Equatable {
        public var http: Endpoint?
        public var https: Endpoint?
        public var socks: Endpoint?
        public var autoConfigURL: String?

        public init(http: Endpoint? = nil, https: Endpoint? = nil, socks: Endpoint? = nil, autoConfigURL: String? = nil) {
            self.http = http
            self.https = https
            self.socks = socks.map { Endpoint(host: $0.host, port: $0.port, isSocks: true) }
            self.autoConfigURL = autoConfigURL
        }

        /// From `CFNetworkCopySystemProxySettings`' dictionary.
        public init(settings: [String: Any]) {
            func endpoint(_ prefix: String) -> Endpoint? {
                guard (settings["\(prefix)Enable"] as? NSNumber)?.boolValue == true,
                      let host = settings["\(prefix)Proxy"] as? String, !host.isEmpty,
                      let port = (settings["\(prefix)Port"] as? NSNumber)?.intValue else { return nil }
                return Endpoint(host: host, port: port)
            }
            http = endpoint("HTTP")
            https = endpoint("HTTPS")
            socks = endpoint("SOCKS").map { Endpoint(host: $0.host, port: $0.port, isSocks: true) }
            if (settings["ProxyAutoConfigEnable"] as? NSNumber)?.boolValue == true {
                autoConfigURL = settings["ProxyAutoConfigURLString"] as? String
            }
        }

        public var isOn: Bool { http != nil || https != nil || socks != nil || autoConfigURL != nil }

        /// Each address once, HTTPS first.
        public var endpoints: [Endpoint] {
            [https, http, socks].compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
    }

    /// What a terminal has: `https_proxy` first, as that is what most downloads use.
    public static func shellProxy(_ variables: [String: String]) -> Endpoint? {
        ["https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY", "http_proxy", "HTTP_PROXY"]
            .lazy.compactMap { variables[$0].flatMap(Endpoint.init(url:)) }.first
    }

    /// `ssh -G host`'s `proxycommand` or `proxyjump`; nil when SSH goes direct.
    public static func sshProxy(_ printed: String) -> String? {
        for line in printed.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: " ", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = pair[0].lowercased()
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            if (key == "proxycommand" || key == "proxyjump"), value.lowercased() != "none" { return value }
        }
        return nil
    }

    /// `proxy` or `https-proxy` from an `.npmrc`, without any password in it.
    public static func npmProxy(_ npmrc: String) -> String? {
        var found: [String: String] = [:]
        for line in npmrc.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), !trimmed.hasPrefix(";") else { continue }
            let pair = trimmed.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            found[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        return (found["https-proxy"] ?? found["proxy"]).map(Endpoint.display)
    }

    /// The lines to add to `~/.ssh/config` so SSH to `host` goes through `proxy`: SOCKS5
    /// when there is a SOCKS port, else HTTP CONNECT.
    public static func sshSuggestion(host: String, proxy: Endpoint) -> String {
        "Host \(host)\n  ProxyCommand nc -X \(proxy.isSocks ? "5" : "connect") -x \(proxy.label) %h %p"
    }

    // MARK: - The rows

    public struct Row: Sendable, Equatable, Identifiable {
        public enum Route: Sendable, Equatable {
            /// Goes through a proxy, as wanted.
            case proxied
            /// Goes direct, and that is fine: no proxy in use anywhere.
            case direct
            /// Goes direct while a proxy is in use elsewhere: the likely reason for slowness.
            case bypasses
            /// The proxy it points at is not listening.
            case broken
        }

        public let tool: String
        public let route: Route
        public let summary: String
        /// Text to copy that fixes it, such as a config snippet or a command.
        public let fix: String?
        /// Where the fix goes.
        public let fixNote: String?
        public var id: String { tool }

        public init(tool: String, route: Route, summary: String, fix: String? = nil, fixNote: String? = nil) {
            self.tool = tool
            self.route = route
            self.summary = summary
            self.fix = fix
            self.fixNote = fix == nil ? nil : fixNote
        }
    }

    /// What was read from this Mac.
    public struct Readings: Sendable, Equatable {
        public var system = SystemProxy()
        /// Proxy addresses that answered a TCP connect.
        public var listening: Set<Endpoint> = []
        public var shellVariables: [String: String] = [:]
        public var gitHTTPProxy: String?
        /// Nil when ssh could not be asked.
        public var sshConfig: String?
        public var sshHost = "github.com"
        public var npmrc: String?

        public init() {}
    }

    /// The card in one line: which tools need a look, else that all is as it should be.
    public static func summary(_ rows: [Row]) -> String {
        func tools(_ route: Row.Route) -> String { rows.filter { $0.route == route }.map(\.tool).joined(separator: "、") }
        let proxied = rows.contains { $0.route == .proxied }
        var parts: [String] = []
        if !tools(.broken).isEmpty { parts.append("\(tools(.broken)) 的代理连不上") }
        if !tools(.bypasses).isEmpty { parts.append("\(tools(.bypasses)) 没走代理") }
        // Direct is only worth naming next to tools that do use a proxy.
        if proxied, !tools(.direct).isEmpty { parts.append("\(tools(.direct)) 直连") }
        if parts.isEmpty { return proxied ? "都走代理" : "没开代理，都直连" }
        return parts.joined(separator: "，") + (proxied ? "，其他走代理" : "")
    }

    public static func rows(_ r: Readings) -> [Row] {
        let shell = shellProxy(r.shellVariables)
        let anyProxy = r.system.isOn || shell != nil
        func state(of endpoint: Endpoint) -> Row.Route {
            endpoint.isLocal && !r.listening.contains(endpoint) ? .broken : .proxied
        }
        var rows: [Row] = []

        // The system proxy: browsers and most apps.
        if let first = r.system.endpoints.first {
            let route = state(of: first)
            // A mixed port is listed as both HTTP and SOCKS: name it once.
            let all = r.system.endpoints.map(\.label).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: "、")
            rows.append(Row(tool: "系统代理", route: route,
                            summary: route == .broken
                                ? "设成了 \(all)，但这个端口没人在听：代理软件可能没开，浏览器和大部分 app 会连不上"
                                : "浏览器和大部分 app 走 \(all)",
                            fix: nil))
        } else if let pac = r.system.autoConfigURL {
            rows.append(Row(tool: "系统代理", route: .proxied, summary: "用自动代理配置（PAC）：\(pac)", fix: nil))
        } else {
            rows.append(Row(tool: "系统代理", route: .direct, summary: "没开，浏览器和 app 都直连", fix: nil))
        }

        // The terminal: curl, brew, pip, npm and git over HTTPS read these.
        let suggested = r.system.https ?? r.system.http
        if let shell {
            let route = state(of: shell)
            rows.append(Row(tool: "终端", route: route,
                            summary: route == .broken
                                ? "环境变量指向 \(shell.label)，但没人在听"
                                : "curl、brew、pip 等命令走 \(shell.label)（环境变量）",
                            fix: nil))
        } else {
            rows.append(Row(tool: "终端", route: anyProxy ? .bypasses : .direct,
                            summary: anyProxy ? "没设代理环境变量，终端里的命令都直连，不走系统代理" : "没设代理，终端里的命令都直连",
                            fix: suggested.map { "export https_proxy=http://\($0.label) http_proxy=http://\($0.label)" },
                            fixNote: "加到 ~/.zshrc 末尾，新开的终端生效"))
        }

        // git over HTTPS: its own setting, else the terminal's.
        if let configured = r.gitHTTPProxy.map(Endpoint.display) {
            let route = Endpoint(url: configured).map(state(of:)) ?? .proxied
            rows.append(Row(tool: "git（HTTPS）", route: route,
                            summary: route == .broken ? "git 配置了 \(configured)，但没人在听" : "走 \(configured)（git 自己的 http.proxy）",
                            fix: nil))
        } else if let shell {
            rows.append(Row(tool: "git（HTTPS）", route: state(of: shell), summary: "跟终端一样，走 \(shell.label)", fix: nil))
        } else {
            rows.append(Row(tool: "git（HTTPS）", route: anyProxy ? .bypasses : .direct,
                            summary: "https:// 开头的仓库直连",
                            fix: suggested.map { "git config --global http.proxy http://\($0.label)" },
                            fixNote: "在终端执行一次；不想要了用 git config --global --unset http.proxy"))
        }

        // git over SSH: only ~/.ssh/config counts.
        if let config = r.sshConfig {
            if let proxy = sshProxy(config) {
                rows.append(Row(tool: "git（SSH）", route: .proxied, summary: "连 \(r.sshHost) 走 \(proxy)", fix: nil))
            } else {
                let via = r.system.socks ?? shell ?? suggested
                rows.append(Row(tool: "git（SSH）", route: anyProxy ? .bypasses : .direct,
                                summary: "git@\(r.sshHost) 开头的仓库直连：SSH 不读代理环境变量，也不走系统代理",
                                fix: via.map { sshSuggestion(host: r.sshHost, proxy: $0) },
                                fixNote: "加到 ~/.ssh/config 最前面（改之前先备份）；如果已经有 Host \(r.sshHost) 一段，只把 ProxyCommand 这行加进去"))
            }
        }

        // npm: .npmrc, else the terminal's.
        if let configured = r.npmrc.flatMap(npmProxy) {
            rows.append(Row(tool: "npm", route: .proxied, summary: "走 \(configured)（.npmrc）", fix: nil))
        } else if let shell {
            rows.append(Row(tool: "npm", route: state(of: shell), summary: "跟终端一样，走 \(shell.label)", fix: nil))
        } else {
            rows.append(Row(tool: "npm", route: anyProxy ? .bypasses : .direct, summary: "直连",
                            fix: suggested.map { "npm config set proxy http://\($0.label)" },
                            fixNote: "在终端执行一次"))
        }
        return rows
    }
}
