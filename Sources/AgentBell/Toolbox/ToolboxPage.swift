import SwiftUI

extension BellLayout {
    /// The narrowest a card on the tool pages gets: their grids add a column whenever
    /// another one this wide fits, instead of each page keeping its own breakpoints.
    static let toolCardMinWidth: CGFloat = 360
}

/// A small collection of standalone utilities.
struct ToolboxPage: View {
    let importConfig: () -> Void
    private let config = ToolboxConfigStore.shared

    var body: some View {
        WorkspacePage(maxWidth: BellLayout.toolboxWidth) { width in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: BellLayout.toolCardMinWidth),
                                             spacing: BellLayout.sectionGap, alignment: .top)],
                          alignment: .leading, spacing: BellLayout.sectionGap) {
                    if config.environments.isEmpty {
                        WorkerLogSetupCard(importConfig: importConfig)
                    } else {
                        WorkerLogCard(environments: config.environments)
                    }
                    IDConverterCard()
                    TimestampCard()
                    JWTCard()
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, BellLayout.inset)
            }
        }
    }
}

private struct WorkerLogSetupCard: View {
    let importConfig: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "会话日志", symbol: "doc.text.magnifyingglass")
            Text("导入日志环境配置后，即可按房间名查找 OSS 日志。")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("导入日志配置…", systemImage: "square.and.arrow.down", action: importConfig)
                .buttonStyle(.bordered)
        }
        .toolCard()
    }
}
