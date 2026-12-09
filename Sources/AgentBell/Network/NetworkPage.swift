import SwiftUI

/// Where a connection stops, and the network tools that go with that question.
struct NetworkPage: View {
    var body: some View {
        WorkspacePage(maxWidth: BellLayout.toolboxWidth) { width in
            ScrollView {
                VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                    ConnectivityCard()
                    ProxyCard()
                    PortUsageCard()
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
