import SwiftUI

// What a feature hands the app that hosts it: its pages and the cards on them. The host
// lists the pages in its sidebar, gives them shortcuts, lets Settings turn pages and cards
// off, and draws a page of cards itself. A feature never sees the host's own state.

/// What the host passes a page or card each time it draws it.
public struct FeatureContext {
    /// Opens the host's import and export settings, where a feature's files come in.
    public let openTransferSettings: @MainActor () -> Void
    /// Bumped each time the host's panel comes back on this page: the view stays where it
    /// was, so `onAppear` does not run again.
    public let visit: Int
    /// Bumped by ⌘F on a page with its own search field, which then takes the focus.
    public let searchFocusRequest: Int
    /// The project the tool pages are looking at, nil for 通用. One for all of them, so
    /// moving between pages keeps it; it starts as the project in front.
    public let project: String?
    /// The projects worth offering in a `ProjectScopeBar`: the host's own and every
    /// project that some page saved items for.
    public let projects: [String]
    public let selectProject: @MainActor (String?) -> Void

    public init(openTransferSettings: @escaping @MainActor () -> Void, visit: Int, searchFocusRequest: Int,
                project: String?, projects: [String], selectProject: @escaping @MainActor (String?) -> Void) {
        self.openTransferSettings = openTransferSettings
        self.visit = visit
        self.searchFocusRequest = searchFocusRequest
        self.project = project
        self.projects = projects
        self.selectProject = selectProject
    }
}

/// One card on a page of cards, which Settings can turn off on its own.
public struct FeatureCard: Identifiable, Sendable {
    /// Stored while the card is off, so it never changes once shipped.
    public let id: String
    public let title: String
    /// One line under the card's switch in Settings.
    public let note: String
    public let content: @MainActor @Sendable (FeatureContext) -> AnyView

    public init(id: String, title: String, note: String,
                content: @escaping @MainActor @Sendable (FeatureContext) -> some View) {
        self.id = id
        self.title = title
        self.note = note
        self.content = { AnyView(content($0)) }
    }
}

/// A page in the host's sidebar.
public struct FeaturePage: Identifiable, Sendable {
    public enum CardLayout: Sendable {
        /// Side by side wherever another card fits.
        case grid
        /// One under another, in the order given.
        case column
    }

    public enum Content: Sendable {
        /// Cards the host lays out, leaving out the ones turned off.
        case cards([FeatureCard], CardLayout)
        /// A page that draws itself.
        case view(@MainActor @Sendable (FeatureContext) -> AnyView)
    }

    /// Stored while the page is off, so it never changes once shipped.
    public let id: String
    public let title: String
    /// An SF Symbol name.
    public let symbol: String
    /// The sidebar's tooltip and the line under the page's switch in Settings.
    public let note: String
    public let content: Content
    /// How wide the page's column gets; the host's header lines up with it.
    public let maxWidth: CGFloat
    /// Called each time the host's panel goes away, whatever page it showed.
    public let panelDidHide: (@MainActor @Sendable () -> Void)?
    /// While this says yes, a click outside does not put the host's panel away: a system
    /// prompt this feature asked for has the focus.
    public let holdsPanel: (@MainActor @Sendable () -> Bool)?
    /// Has its own search field: ⌘F goes to it, through `FeatureContext.searchFocusRequest`.
    public let searchable: Bool
    /// The projects this page saved items for, offered on every page's project picker.
    public let storedProjects: (@MainActor @Sendable () -> [String])?

    /// The cards Settings can turn off one by one; none on a page that draws itself.
    public var cards: [FeatureCard] {
        if case let .cards(cards, _) = content { return cards }
        return []
    }

    /// A page of cards, drawn by the host.
    public init(id: String, title: String, symbol: String, note: String, layout: CardLayout, cards: [FeatureCard]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.note = note
        self.content = .cards(cards, layout)
        self.maxWidth = BellLayout.toolboxWidth
        self.panelDidHide = nil
        self.holdsPanel = nil
        self.searchable = false
        self.storedProjects = nil
    }

    /// A page that draws itself.
    public init(id: String, title: String, symbol: String, note: String,
                maxWidth: CGFloat = BellLayout.toolboxWidth,
                searchable: Bool = false,
                storedProjects: (@MainActor @Sendable () -> [String])? = nil,
                panelDidHide: (@MainActor @Sendable () -> Void)? = nil,
                holdsPanel: (@MainActor @Sendable () -> Bool)? = nil,
                content: @escaping @MainActor @Sendable (FeatureContext) -> some View) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.note = note
        self.content = .view { AnyView(content($0)) }
        self.maxWidth = maxWidth
        self.panelDidHide = panelDidHide
        self.holdsPanel = holdsPanel
        self.searchable = searchable
        self.storedProjects = storedProjects
    }
}
