import SwiftUI

/// A small collection of standalone utilities.
struct ToolboxPage: View {
    private let config = ToolboxConfigStore.shared

    var body: some View {
        WorkspacePage { width in
            ScrollView {
                let layout = width >= BellLayout.splitToolWidth
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: BellLayout.sectionGap))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: BellLayout.sectionGap))
                layout {
                    if config.environments.isEmpty {
                        WorkerLogSetupCard()
                    } else {
                        WorkerLogCard(environments: config.environments)
                    }
                    IDConverterCard()
                }
                .padding(.vertical, BellLayout.inset)
            }
        }
    }
}

private struct WorkerLogSetupCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "会话日志", symbol: "doc.text.magnifyingglass")
            Text("从右上角的「导入／导出」导入配置后，就能按房间名查找 OSS 日志。")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toolCard()
    }
}
