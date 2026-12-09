import Foundation
import Observation

/// The cards on the tool pages that can be turned off in Settings › 工具.
enum ToolCard: String, CaseIterable, Identifiable {
    case workerLog, idConverter, timestamp, jwt
    case localNetwork, connectivity, dnsCompare, devSites, proxy, speedTest, ports

    var id: String { rawValue }

    var page: ToolPage {
        switch self {
        case .workerLog, .idConverter, .timestamp, .jwt: .toolbox
        default: .network
        }
    }

    var title: String {
        switch self {
        case .workerLog: "会话日志"
        case .idConverter: "ID 转换"
        case .timestamp: "时间戳"
        case .jwt: "JWT 解码"
        case .localNetwork: "本机网络"
        case .connectivity: "连通性检查"
        case .dnsCompare: "DNS 对比"
        case .devSites: "开发站点"
        case .proxy: "代理"
        case .speedTest: "测速"
        case .ports: "端口占用"
        }
    }

    var note: String {
        switch self {
        case .workerLog: "按房间名查找 OSS 日志"
        case .idConverter: "UUID 和短 ID 互转"
        case .timestamp: "Unix 时间戳和日期互转"
        case .jwt: "看 JWT 的头和载荷，不验签"
        case .localNetwork: "内网 IP、MAC、网关、DNS，以及网站看到的出口 IP"
        case .connectivity: "从本机到目标一层层查，看卡在哪"
        case .dnsCompare: "同一个域名问不同的 DNS，看谁解析不出来"
        case .devSites: "Claude、OpenAI、GitHub、npm 等常用服务能不能连上"
        case .proxy: "每个工具走不走代理，GitHub 直连和代理测速"
        case .speedTest: "用 macOS 自带的 networkQuality 测上下行速度"
        case .ports: "哪些进程占着端口，可以结束"
        }
    }

    static func on(_ page: ToolPage) -> [ToolCard] { allCases.filter { $0.page == page } }
}

/// Which tool pages and cards are on. Everything is on until turned off; what is off
/// is remembered, so a page or card added later shows up by itself.
@MainActor @Observable
final class ToolVisibility {
    static let shared = ToolVisibility()
    private static let pagesKey = "tools.hiddenPages"
    private static let cardsKey = "tools.hiddenCards"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var hiddenPages: Set<String>
    private(set) var hiddenCards: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hiddenPages = Set(defaults.stringArray(forKey: Self.pagesKey) ?? [])
        hiddenCards = Set(defaults.stringArray(forKey: Self.cardsKey) ?? [])
    }

    /// 消息 and 需求 are no tools and are always shown.
    func isShown(_ page: ToolPage) -> Bool { !page.isTool || !hiddenPages.contains(page.rawValue) }

    func isShown(_ card: ToolCard) -> Bool { !hiddenCards.contains(card.rawValue) }

    var visibleTools: [ToolPage] { ToolPage.tools.filter(isShown) }

    /// The page to go back to when the one last open has been turned off.
    func reopenable(_ last: ToolPage) -> ToolPage? { isShown(last) ? last : visibleTools.first }

    func set(_ page: ToolPage, shown: Bool) {
        hiddenPages = shown ? hiddenPages.subtracting([page.rawValue]) : hiddenPages.union([page.rawValue])
        defaults.set(hiddenPages.sorted(), forKey: Self.pagesKey)
    }

    func set(_ card: ToolCard, shown: Bool) {
        hiddenCards = shown ? hiddenCards.subtracting([card.rawValue]) : hiddenCards.union([card.rawValue])
        defaults.set(hiddenCards.sorted(), forKey: Self.cardsKey)
    }
}
