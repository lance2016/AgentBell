import SwiftUI

/// Where a connection stops, and the network tools that go with that question.
struct NetworkPage: View {
    var body: some View {
        WorkspacePage(maxWidth: BellLayout.toolboxWidth) { width in
            ScrollView {
                VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                    ConnectivityCard()
                    ProxyCard()
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, BellLayout.inset)
            }
        }
    }
}
