import BellUI
import SwiftUI

/// This Mac's network, where a connection stops, and the network tools that go with
/// those questions, in the order the cards are listed in Settings › 工具.
struct NetworkPage: View {
    private let visibility = ToolVisibility.shared

    var body: some View {
        WorkspacePage(maxWidth: BellLayout.toolboxWidth) { width in
            ScrollView {
                VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                    ForEach(ToolCard.on(.network).filter(visibility.isShown)) { card in
                        switch card {
                        case .localNetwork: LocalNetworkCard()
                        case .connectivity: ConnectivityCard()
                        case .dnsCompare: DNSCompareCard()
                        case .devSites: DevSitesCard()
                        case .proxy: ProxyCard()
                        case .speedTest: SpeedTestCard()
                        case .ports: PortUsageCard()
                        default: EmptyView()
                        }
                    }
                    if !ToolCard.on(.network).contains(where: visibility.isShown) { AllCardsOff() }
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, BellLayout.inset)
            }
        }
    }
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
