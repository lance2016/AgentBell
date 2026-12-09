import CFNetwork
import Foundation

/// The services a developer's tools reach every day, each tried over HTTPS the way a
/// browser goes, with the way the system proxy sends it. A domestic site comes first as
/// the yardstick: if it works and the rest do not, the problem is the way abroad.
public enum SiteCheck {
    public struct Site: Sendable, Equatable, Identifiable {
        public let name: String
        public let host: String

        public var id: String { host }

        public init(name: String, host: String) {
            self.name = name
            self.host = host
        }
    }

    public static let sites = [
        Site(name: "百度（国内对照）", host: "www.baidu.com"),
        Site(name: "Claude API", host: "api.anthropic.com"),
        Site(name: "OpenAI API", host: "api.openai.com"),
        Site(name: "GitHub", host: "github.com"),
        Site(name: "GitHub 文件", host: "raw.githubusercontent.com"),
        Site(name: "npm", host: "registry.npmjs.org"),
        Site(name: "PyPI", host: "pypi.org"),
        Site(name: "Docker Hub", host: "registry-1.docker.io"),
    ]

    public enum Route: Sendable, Hashable {
        case direct
        case proxy(String)
        /// A PAC file decides, which only running it would tell.
        case autoConfig

        public var label: String {
            switch self {
            case .direct: "直连"
            case .proxy(let address): "代理 \(address)"
            case .autoConfig: "PAC 决定"
            }
        }
    }

    public enum Outcome: Sendable, Equatable {
        case answered(status: Int, milliseconds: Int)
        case failed(String)
    }

    public struct Result: Sendable, Equatable {
        public let route: Route
        public let outcome: Outcome

        public init(route: Route, outcome: Outcome) {
            self.route = route
            self.outcome = outcome
        }
    }

    public static func check(_ site: Site) async -> Result {
        let url = URL(string: "https://\(site.host)/")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let start = Date()
        let outcome: Outcome
        do {
            let (_, response) = try await session.data(for: request)
            outcome = .answered(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                                milliseconds: Int(Date().timeIntervalSince(start) * 1000))
        } catch let error as URLError {
            outcome = .failed(reason(error))
        } catch {
            outcome = .failed(error.localizedDescription)
        }
        return Result(route: route(for: url), outcome: outcome)
    }

    public static func checkAll(report: @escaping @MainActor @Sendable (Site, Result) -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for site in sites {
                group.addTask { await report(site, await check(site)) }
            }
        }
    }

    /// Where the system proxy settings send the URL.
    static func route(for url: URL) -> Route {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[CFString: Any]],
              let first = proxies.first, let type = first[kCFProxyTypeKey] as? String else { return .direct }
        if type == kCFProxyTypeNone as String { return .direct }
        if type == kCFProxyTypeAutoConfigurationURL as String || type == kCFProxyTypeAutoConfigurationJavaScript as String {
            return .autoConfig
        }
        let host = first[kCFProxyHostNameKey] as? String ?? ""
        let port = (first[kCFProxyPortNumberKey] as? NSNumber)?.intValue
        return .proxy(port.map { "\(host):\($0)" } ?? host)
    }

    static func reason(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: "8 秒没有回应"
        case .cannotFindHost, .dnsLookupFailed: "域名解析不出来"
        case .cannotConnectToHost: "连不上"
        case .networkConnectionLost: "连接中途断了"
        case .notConnectedToInternet: "没有联网"
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .clientCertificateRejected, .secureConnectionFailed:
            "HTTPS 证书或加密握手出错（公司网络的 HTTPS 检查常会这样）"
        default: error.localizedDescription
        }
    }

    public enum Grade: Sendable, Equatable {
        case reachable, limited, unreachable
    }

    /// Any answer means the way there works; 403 and 451 often mean the service refuses
    /// the region the request comes from, 5xx that the service itself is in trouble.
    public static func grade(_ outcome: Outcome) -> (grade: Grade, summary: String) {
        switch outcome {
        case .answered(let status, let ms):
            switch status {
            case 403, 451: return (.limited, "\(ms) 毫秒，但被拒绝（HTTP \(status)），可能是地区限制")
            case 500...: return (.limited, "\(ms) 毫秒，服务出错（HTTP \(status)）")
            default: return (.reachable, "\(ms) 毫秒")
            }
        case .failed(let reason):
            return (.unreachable, reason)
        }
    }

    /// One sentence over all the rows, nil until every site has answered.
    public static func verdict(_ results: [String: Result]) -> String? {
        guard results.count == sites.count else { return nil }
        let grades = sites.map { (site: $0, grade: results[$0.host].map { grade($0.outcome).grade } ?? .unreachable) }
        let domesticOK = grades.first?.grade == .reachable
        let abroadFailed = grades.dropFirst().filter { $0.grade != .reachable }
        let failed = grades.filter { $0.grade != .reachable }.map(\.site.name)
        if failed.count == grades.count { return "国内网站也连不上：先查本机网络" }
        if failed.isEmpty { return "都能连上" }
        if domesticOK && abroadFailed.count == grades.count - 1 { return "国内正常，国外的都连不上：检查代理或 VPN 有没有开" }
        return "\(failed.joined(separator: "、")) 有问题，其余正常"
    }
}
