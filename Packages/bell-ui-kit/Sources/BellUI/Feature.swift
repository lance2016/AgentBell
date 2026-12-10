import SwiftUI

// What a feature hands the app that hosts it: its pages and the cards on them. The host
// lists the pages in its sidebar, gives them shortcuts, lets Settings turn pages and cards
// off, and draws a page of cards itself. A feature never sees the host's own state.

/// What the host passes a page or card each time it draws it.
public struct FeatureContext {
    /// Opens the host's import and export settings, where a feature's files come in.
    public let openTransferSettings: @MainActor () -> Void

    public init(openTransferSettings: @escaping @MainActor () -> Void) {
        self.openTransferSettings = openTransferSettings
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

    /// Stored while the page is off, so it never changes once shipped.
    public let id: String
    public let title: String
    /// An SF Symbol name.
    public let symbol: String
    /// The sidebar's tooltip and the line under the page's switch in Settings.
    public let note: String
    public let cards: [FeatureCard]
    public let layout: CardLayout

    /// A page of cards, drawn by the host.
    public init(id: String, title: String, symbol: String, note: String, layout: CardLayout, cards: [FeatureCard]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.note = note
        self.layout = layout
        self.cards = cards
    }
}
