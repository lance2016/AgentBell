import BellUI
import SwiftUI
#if LOCAL_EXTENSIONS
import LumoExtensions
#endif

/// Pages from a package kept on this machine only (see Package.swift). They show as one more
/// tool; nothing in this repository says what they are.
enum LocalExtensions {
    struct Page: Identifiable, Sendable {
        let id: String
        let title: String
        let symbol: String
        let note: String
        let view: @MainActor @Sendable () -> AnyView
    }

    static let pages: [Page] = {
        #if LOCAL_EXTENSIONS
        LumoExtensions.pages.map { Page(id: $0.id, title: $0.title, symbol: $0.symbol, note: $0.note, view: $0.view) }
        #else
        []
        #endif
    }()

    /// One more tool when this build has local pages: a single page goes by its own name,
    /// several share one.
    static let feature: FeaturePage? = pages.isEmpty ? nil : FeaturePage(
        id: "local",
        title: pages.count == 1 ? pages[0].title : "本地扩展",
        symbol: pages.count == 1 ? pages[0].symbol : "puzzlepiece.extension",
        note: pages.count == 1 ? pages[0].note : pages.map(\.title).joined(separator: "、"),
        maxWidth: BellLayout.workspaceWidth
    ) { _ in
        LocalExtensionsPage()
    }
}

struct LocalExtensionsPage: View {
    @State private var picked = LocalExtensions.pages.first?.id

    var body: some View {
        VStack(spacing: 0) {
            if LocalExtensions.pages.count > 1 {
                Picker("本地扩展", selection: $picked) {
                    ForEach(LocalExtensions.pages) { Text($0.title).tag(Optional($0.id)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                // Under the header's title, as every page's column starts.
                .pageColumn()
                .padding(.vertical, 8)
            }
            if let page = LocalExtensions.pages.first(where: { $0.id == picked }) {
                page.view()
            }
        }
    }
}
