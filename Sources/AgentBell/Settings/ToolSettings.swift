import BellUI
import SwiftUI

/// Settings › 工具: which tool pages the sidebar lists and which cards the pages of cards
/// show. Everything starts on.
struct ToolSettings: View {
    private let visibility = ToolVisibility.shared

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.tools) }
            Section {
                ForEach(ToolPage.tools, id: \.self) { page in
                    Toggle(isOn: binding(page)) {
                        Text(page.title)
                        Text(page.note)
                    }
                }
            } header: {
                Text("侧栏里的工具")
            } footer: {
                Text("关掉的页面从侧栏和「显示」菜单里拿掉，它的快捷键不再起作用，其他页面的快捷键不变")
            }
            ForEach(Features.pages.filter { !$0.cards.isEmpty }) { cards(on: $0) }
        }
    }

    /// A page's cards, greyed out while the page itself is off.
    private func cards(on page: FeaturePage) -> some View {
        Section("\(page.title)的卡片") {
            ForEach(page.cards) { card in
                Toggle(isOn: binding(card)) {
                    Text(card.title)
                    Text(card.note)
                }
            }
        }
        .disabled(!visibility.isShown(.feature(page.id)))
    }

    private func binding(_ page: ToolPage) -> Binding<Bool> {
        Binding(get: { visibility.isShown(page) }, set: { visibility.set(page, shown: $0) })
    }

    private func binding(_ card: FeatureCard) -> Binding<Bool> {
        Binding(get: { visibility.isShown(card: card.id) }, set: { visibility.set(card: card.id, shown: $0) })
    }
}
