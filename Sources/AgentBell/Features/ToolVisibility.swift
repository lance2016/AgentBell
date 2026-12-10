import Foundation
import Observation

/// Which tool pages and cards are on. Everything is on until turned off; what is off
/// is remembered by id, so a page or card added later shows up by itself.
@MainActor @Observable
final class ToolVisibility {
    static let shared = ToolVisibility()
    private static let pagesKey = "tools.hiddenPages"
    private static let cardsKey = "tools.hiddenCards"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var hiddenPages: Set<String>
    private(set) var hiddenCards: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hiddenPages = Set(defaults.stringArray(forKey: Self.pagesKey) ?? [])
        hiddenCards = Set(defaults.stringArray(forKey: Self.cardsKey) ?? [])
    }

    /// 消息 and 需求 are no tools and are always shown.
    func isShown(_ page: ToolPage) -> Bool { !page.isTool || !hiddenPages.contains(page.id) }

    func isShown(card id: String) -> Bool { !hiddenCards.contains(id) }

    var visibleTools: [ToolPage] { ToolPage.tools.filter(isShown) }

    func set(_ page: ToolPage, shown: Bool) {
        hiddenPages = shown ? hiddenPages.subtracting([page.id]) : hiddenPages.union([page.id])
        defaults.set(hiddenPages.sorted(), forKey: Self.pagesKey)
    }

    func set(card id: String, shown: Bool) {
        hiddenCards = shown ? hiddenCards.subtracting([id]) : hiddenCards.union([id])
        defaults.set(hiddenCards.sorted(), forKey: Self.cardsKey)
    }
}
