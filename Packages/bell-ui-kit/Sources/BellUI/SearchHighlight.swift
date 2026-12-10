import AppKit
import SwiftUI

/// Marks every place a search term occurs, as Mail and Finder do: the system's find
/// highlight behind the words, dark text on it in either appearance.
public enum SearchHighlight {
    /// The same loose match as the search itself: case, accents and width ignored.
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func contains(_ text: String?, _ term: String?) -> Bool {
        guard let text, let term, !term.isEmpty else { return false }
        return text.range(of: term, options: options) != nil
    }

    public static func text(_ text: String, term: String?) -> AttributedString {
        var result = AttributedString(text)
        guard let term, !term.isEmpty else { return result }
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let found = text.range(of: term, options: options, range: searchStart..<text.endIndex) {
            if let lower = AttributedString.Index(found.lowerBound, within: result),
               let upper = AttributedString.Index(found.upperBound, within: result) {
                result[lower..<upper].backgroundColor = Color(nsColor: .findHighlightColor)
                result[lower..<upper].foregroundColor = .black
            }
            searchStart = found.upperBound
        }
        return result
    }
}
