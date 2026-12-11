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
        switch page.content {
        case let .cards(cards, layout):
            FeatureCardsPage(cards: cards, layout: layout, maxWidth: page.maxWidth, context: context)
        case let .view(content): content(context)
        }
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
        WorkspacePage(maxWidth: maxWidth) { width in
            ScrollView {
                VStack(spacing: 0) {
                    switch layout {
                    case .grid:
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: BellLayout.toolCardMinWidth),
                                                     spacing: BellLayout.sectionGap, alignment: .top)],
                                  alignment: .leading, spacing: BellLayout.sectionGap) {
                            ForEach(cards) { $0.content(context) }
                        }
                    case .column:
                        VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                            ForEach(cards) { $0.content(context) }
                        }
                    }
                    if cards.isEmpty { AllCardsOff() }
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, BellLayout.inset)
            }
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
