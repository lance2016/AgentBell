import BellSupport
import CFNetwork
import Foundation

/// Reads `ProxyAudit.Readings` from this Mac. Only proxy settings are read: the login
/// shell prints just the proxy variables, and of `.npmrc` (which may hold tokens) only
/// the proxy keys are kept.
public enum ProxyProbes {
    public static func read(sshHost: String = "github.com") async -> ProxyAudit.Readings {
        var readings = ProxyAudit.Readings()
        readings.sshHost = sshHost
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
        readings.system = ProxyAudit.SystemProxy(settings: settings)
        async let shell = LoginShell.proxyVariables()
        async let git = gitProxy()
        async let ssh = sshConfig(for: sshHost)
        readings.shellVariables = await shell
        readings.gitHTTPProxy = await git
        readings.sshConfig = await ssh
        readings.npmrc = npmProxyLines()

        var local = readings.system.endpoints
        if let shellProxy = ProxyAudit.shellProxy(readings.shellVariables) { local.append(shellProxy) }
        if let git = readings.gitHTTPProxy.flatMap(ProxyAudit.Endpoint.init(url:)) { local.append(git) }
        for endpoint in Set(local) where endpoint.isLocal {
            if case .open = await NetworkProbes.connect(host: endpoint.host, port: UInt16(clamping: endpoint.port), timeout: 1) {
                readings.listening.insert(endpoint)
            }
        }
        return readings
    }

    private static func gitProxy() async -> String? {
        guard let git = CommandLineTool.gitCandidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        for key in ["http.proxy", "https.proxy"] {
            if let output = try? await ProcessRunner.run(URL(fileURLWithPath: git), arguments: ["config", "--global", "--get", key], timeout: 5),
               output.exitCode == 0 {
                let value = String(decoding: output.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// `ssh -G host`: the settings ssh would use, `~/.ssh/config` applied. Nothing is
    /// connected.
    private static func sshConfig(for host: String) async -> String? {
        guard let output = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ssh"), arguments: ["-G", host], timeout: 5),
              output.exitCode == 0 else { return nil }
        return String(decoding: output.standardOutput, as: UTF8.self)
    }

    /// The proxy lines of `~/.npmrc`, nothing else from it.
    private static func npmProxyLines() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".npmrc")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline)
            .filter { line in
                let key = line.split(separator: "=").first?.trimmingCharacters(in: .whitespaces).lowercased()
                return key == "proxy" || key == "https-proxy"
            }
            .joined(separator: "\n")
    }
}

/// How fast a GitHub download goes, straight or through a proxy, so the two can be
/// compared. Reads at most `limit` bytes or for `duration`, whichever comes first.
public enum DownloadSpeed {
    /// A tagged source archive, served by GitHub's download host like release files.
    public static let sampleURL = URL(string: "https://github.com/git/git/archive/refs/tags/v2.40.0.tar.gz")!

    public enum Result: Sendable, Equatable {
        case measured(bytesPerSecond: Double, firstByteMilliseconds: Int)
        case failed(String)
    }

    /// `proxy` nil goes straight, ignoring the system proxy.
    public static func measure(via proxy: ProxyAudit.Endpoint?, url: URL = sampleURL,
                               limit: Int = 8 << 20, duration: TimeInterval = 8) async -> Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.connectionProxyDictionary = proxyDictionary(proxy)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let start = Date()
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return .failed("服务器返回 \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            let firstByte = Date()
            var count = 0
            for try await _ in bytes {
                count += 1
                // The clock is read every 4 KB: on a 2 KB/s line that overshoots by 2 s at most.
                if count >= limit || (count % 4096 == 0 && Date().timeIntervalSince(firstByte) >= duration) { break }
            }
            let seconds = max(Date().timeIntervalSince(firstByte), 0.001)
            return .measured(bytesPerSecond: Double(count) / seconds,
                             firstByteMilliseconds: Int(firstByte.timeIntervalSince(start) * 1000))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func proxyDictionary(_ proxy: ProxyAudit.Endpoint?) -> [AnyHashable: Any] {
        guard let proxy else {
            return ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0]
        }
        if proxy.isSocks {
            return ["SOCKSEnable": 1, "SOCKSProxy": proxy.host, "SOCKSPort": proxy.port]
        }
        return ["HTTPEnable": 1, "HTTPProxy": proxy.host, "HTTPPort": proxy.port,
                "HTTPSEnable": 1, "HTTPSProxy": proxy.host, "HTTPSPort": proxy.port]
    }

    /// One sentence comparing the two, nil until both are known.
    /// `autoConfig` when the system proxy is a PAC file, which has no single address to
    /// compare against.
    public static func verdict(direct: Result?, proxied: Result?, autoConfig: Bool = false) -> String? {
        switch (direct, proxied) {
        case (.measured(let a, _)?, .measured(let b, _)?):
            if b >= a * 2 { return "走代理快得多：让 git、终端都走代理会好很多" }
            if a >= b * 2 { return "直连反而更快：代理这条线路慢，可以换个节点，或者让 GitHub 直连" }
            return "两条路速度差不多，慢的原因不在走没走代理"
        case (.failed?, .measured?):
            return "直连下不动，只能走代理：git 和终端都要配上代理"
        case (.measured?, .failed?):
            return "代理那条路下不动，检查代理软件和节点"
        case (.failed?, .failed?):
            return "两条路都下不动，先用上面的连通性检查查一下 github.com:443"
        case (.measured?, nil):
            return autoConfig ? "系统用的是自动代理配置（PAC），没有固定的代理地址，只测了直连" : "没有设置代理，只测了直连"
        default:
            return nil
        }
    }

    /// `1.2 MB/s`, `340 KB/s`.
    public static func label(_ bytesPerSecond: Double) -> String {
        bytesPerSecond >= 1_048_576
            ? String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
            : "\(Int((bytesPerSecond / 1024).rounded())) KB/s"
    }
}
