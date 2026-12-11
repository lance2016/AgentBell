import BellUI
import CommandsFeature
import NetworkFeature
import QuickLinksFeature
import SecretsFeature
import SwiftUI
import ToolboxFeature

/// The pages features bring. The only place that names them: the sidebar, the shortcuts,
/// Settings › 工具 and the page itself all read this list.
enum Features {
    static let pages: [FeaturePage] = [
        QuickLinksPage.feature, CommandsPage.feature, ToolboxPage.feature, SecretsPage.feature, NetworkPage.feature,
    ] + (LocalExtensions.feature.map { [$0] } ?? [])

    static func page(_ id: String) -> FeaturePage? { pages.first { $0.id == id } }
}

/// A feature's page: drawn by the feature, or its cards laid out here.
struct FeaturePageView: View {
    let page: FeaturePage
    let context: FeatureContext

    var body: some View {
        let context = importingContext
        switch page.content {
        case let .cards(cards, layout):
            FeatureCardsPage(cards: cards, layout: layout, maxWidth: page.maxWidth, context: context)
        case let .view(content): content(context)
        }
    }

    /// Every page asks for Settings › 导入与导出 to bring a file in: it opens with the file
    /// chooser up and the import aimed at the scope the page shows. A page that keeps
    /// nothing per project imports into 通用.
    private var importingContext: FeatureContext {
        let scope = page.storedProjects == nil ? nil : context.project
        let open = context.openTransferSettings
        return FeatureContext(
            openTransferSettings: {
                TransferImportRequest.shared.ask(scope: scope)
                open()
            },
            visit: context.visit, searchFocusRequest: context.searchFocusRequest, project: context.project,
            projects: context.projects, selectProject: context.selectProject
        )
    }
}

/// The cards that are on, side by side or one under another as the feature asks, or
/// where they went when all are off.
private struct FeatureCardsPage: View {
    let cards: [FeatureCard]
    let layout: FeaturePage.CardLayout
    let maxWidth: CGFloat
    let context: FeatureContext
    private let visibility = ToolVisibility.shared

    var body: some View {
        let cards = cards.filter { visibility.isShown(card: $0.id) }
        // The scroll view fills the pane, so the empty room beside a wide window scrolls too.
        ScrollView {
            VStack(spacing: 0) {
                switch layout {
                case .grid:
                    CardColumns {
                        ForEach(cards) { $0.content(context) }
                    }
                case .column:
                    VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                        ForEach(cards) { $0.content(context) }
                    }
                }
                if cards.isEmpty { AllCardsOff() }
            }
            .workspaceColumn(maxWidth: maxWidth)
        }
    }
}

/// A tool page whose cards are all turned off says where they went.
private struct AllCardsOff: View {
    var body: some View {
        Text("这一页的卡片都关掉了，可以在「设置 › 工具」里打开")
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
    }
}
