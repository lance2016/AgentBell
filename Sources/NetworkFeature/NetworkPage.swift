import BellUI
import SwiftUI

/// 网络: this Mac's network, where a connection stops, and the network tools that go with
/// those questions, in this order. Side by side as the toolbox's cards are: one column of
/// short cards left a wide page mostly empty.
public enum NetworkPage {
    public static let feature = FeaturePage(
        id: "network", title: "网络", symbol: "network",
        note: "本机和出口 IP、连通性、DNS、测速，连不上时查出卡在哪",
        layout: .grid,
        cards: [
            FeatureCard(id: "localNetwork", title: "本机网络", note: "内网 IP、MAC、网关、DNS，以及网站看到的出口 IP") { _ in
                LocalNetworkCard()
            },
            FeatureCard(id: "connectivity", title: "连通性检查", note: "从本机到目标一层层查，看卡在哪") { _ in
                ConnectivityCard()
            },
            FeatureCard(id: "dnsCompare", title: "DNS 对比", note: "同一个域名问不同的 DNS，看谁解析不出来") { _ in
                DNSCompareCard()
            },
            FeatureCard(id: "devSites", title: "开发站点", note: "Claude、OpenAI、GitHub、npm 等常用服务能不能连上") { _ in
                DevSitesCard()
            },
            FeatureCard(id: "proxy", title: "代理", note: "每个工具走不走代理，GitHub 直连和代理测速") { _ in
                ProxyCard()
            },
            FeatureCard(id: "speedTest", title: "测速", note: "用 macOS 自带的 networkQuality 测上下行速度") { _ in
                SpeedTestCard()
            },
            FeatureCard(id: "ports", title: "端口占用", note: "哪些进程占着端口，可以结束") { _ in
                PortUsageCard()
            },
        ]
    )
}

/// A network card's title with its action on the right. Every card's title row is the
/// same height, with or without a button.
struct NetworkCardHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            WorkspaceSectionTitle(title: title, symbol: symbol)
            trailing
        }
        .frame(minHeight: 24)
    }
}
