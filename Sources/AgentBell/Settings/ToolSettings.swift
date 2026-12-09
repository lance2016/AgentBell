import SwiftUI

/// Settings › 工具: which tool pages the sidebar lists and which cards the toolbox and
/// the network page show. Everything starts on.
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
            cards(on: .toolbox)
            cards(on: .network)
        }
    }

    /// A page's cards, greyed out while the page itself is off.
    private func cards(on page: ToolPage) -> some View {
        Section("\(page.title)的卡片") {
            ForEach(ToolCard.on(page)) { card in
                Toggle(isOn: binding(card)) {
                    Text(card.title)
                    Text(card.note)
                }
            }
        }
        .disabled(!visibility.isShown(page))
    }

    private func binding(_ page: ToolPage) -> Binding<Bool> {
        Binding(get: { visibility.isShown(page) }, set: { visibility.set(page, shown: $0) })
    }

    private func binding(_ card: ToolCard) -> Binding<Bool> {
        Binding(get: { visibility.isShown(card) }, set: { visibility.set(card, shown: $0) })
    }
}
