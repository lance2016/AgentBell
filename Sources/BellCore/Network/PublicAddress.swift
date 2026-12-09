import Foundation

/// The address websites see this Mac by. Behind a proxy that splits traffic it differs
/// by site, so it is asked three ways: straight past any proxy, of a site in China and
/// of a site abroad, the last two the way a browser goes.
public enum PublicAddress {
    public enum Path: String, CaseIterable, Sendable, Identifiable {
        case direct, domestic, foreign

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .direct: "直连出口"
            case .domestic: "国内网站看到的"
            case .foreign: "国外网站看到的"
            }
        }

        public var note: String {
            switch self {
            case .direct: "绕开系统代理，问 myip.ipip.net"
            case .domestic: "按系统代理设置，问 myip.ipip.net"
            case .foreign: "按系统代理设置，问 ipinfo.io"
            }
        }

        var url: URL {
            switch self {
            case .direct, .domestic: URL(string: "https://myip.ipip.net")!
            case .foreign: URL(string: "https://ipinfo.io/json")!
            }
        }
    }

    public struct Lookup: Sendable, Equatable {
        public let ip: String
        /// Country, region, city and network as the service names them; may be empty.
        public let place: String

        public init(ip: String, place: String) {
            self.ip = ip
            self.place = place
        }
    }

    public enum Result: Sendable, Equatable {
        case found(Lookup)
        case failed(String)

        public var lookup: Lookup? {
            if case .found(let found) = self { return found }
            return nil
        }
    }

    public static func lookUp(_ path: Path) async -> Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        if path == .direct { configuration.connectionProxyDictionary = DownloadSpeed.proxyDictionary(nil) }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(from: path.url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                return .failed("服务返回 \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            let parsed = path == .foreign ? parseIPInfo(data) : parseIPIP(String(decoding: data, as: UTF8.self))
            return parsed.map(Result.found) ?? .failed("看不懂服务的回答")
        } catch let error as URLError where error.code == .timedOut {
            return .failed("8 秒没有回应")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// `当前 IP：203.0.113.7  来自于：中国 上海 上海  电信`; a word repeated next to
    /// itself, as a city that is also its province, is said once.
    public static func parseIPIP(_ text: String) -> Lookup? {
        guard let ipStart = text.range(of: "IP：")?.upperBound else { return nil }
        let ip = text[ipStart...].prefix { !$0.isWhitespace }
        guard !ip.isEmpty else { return nil }
        var words: [Substring] = []
        if let placeStart = text.range(of: "来自于：")?.upperBound {
            for word in text[placeStart...].split(whereSeparator: \.isWhitespace) where words.last != word {
                words.append(word)
            }
        }
        return Lookup(ip: String(ip), place: words.joined(separator: " "))
    }

    /// ipinfo.io's JSON: the country named in Chinese, then region, city and network.
    public static func parseIPInfo(_ data: Data) -> Lookup? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ip = object["ip"] as? String, !ip.isEmpty else { return nil }
        let country = (object["country"] as? String).map { Locale(identifier: "zh_CN").localizedString(forRegionCode: $0) ?? $0 }
        // `AS64500 Example Cloud`: the number means nothing to a reader.
        let network = (object["org"] as? String).map { org in
            org.hasPrefix("AS") ? String(org.drop { !$0.isWhitespace }.dropFirst()) : org
        }
        var words: [String] = []
        for word in [country, object["region"] as? String, object["city"] as? String, network] {
            if let word, !word.isEmpty, words.last != word { words.append(word) }
        }
        return Lookup(ip: ip, place: words.joined(separator: " "))
    }

    /// One sentence on how the three compare, nil until at least two are known.
    /// `tunnel` when the default route leaves by a VPN or a TUN-mode proxy, which no
    /// request can step around.
    public static func verdict(_ results: [Path: Result], tunnel: Bool) -> String? {
        let direct = results[.direct]?.lookup
        let domestic = results[.domestic]?.lookup
        let foreign = results[.foreign]?.lookup
        if let direct, let domestic, let foreign {
            // On a dual-stack network one service may answer over IPv6 and another over
            // IPv4: different addresses then say nothing about the route.
            if Set([direct.ip, domestic.ip, foreign.ip].map { $0.contains(":") }).count > 1 {
                return "有的出口是 IPv6、有的是 IPv4，没法直接比；看每一行的归属地判断走没走代理"
            }
            if direct.ip == foreign.ip && direct.ip != domestic.ip {
                return "国外网站直连，国内网站反而走了别的出口：检查代理的分流规则"
            }
            switch (direct.ip == domestic.ip, domestic.ip == foreign.ip) {
            case (true, true):
                return tunnel
                    ? "三个出口一样：流量全走了 VPN 或代理的 TUN 模式，绕开代理也绕不出去"
                    : "三个出口一样：没有走代理，网站看到的都是你的宽带出口"
            case (true, false):
                // The country alone: the full place is on the row above.
                let country = foreign.place.split(separator: " ").first.map { "（出口在\($0)）" } ?? ""
                return "国内网站直连，国外网站走代理\(country)：分流正常"
            case (false, true):
                return "国内网站也走了代理：代理是全局模式，访问国内网站会绕远路"
            case (false, false):
                return "国内、国外网站各走各的出口，都不是直连出口：可能同时开了 VPN 和代理"
            }
        }
        if domestic != nil || direct != nil, results[.foreign].map({ $0.lookup == nil }) == true {
            return "国外的查询服务连不上：多半没开代理，或代理坏了"
        }
        if domestic != nil || foreign != nil, results[.direct].map({ $0.lookup == nil }) == true {
            return "绕开代理就查不到：这台 Mac 可能只能通过代理上网"
        }
        return nil
    }
}
