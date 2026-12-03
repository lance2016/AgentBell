import Foundation

/// Product name only. Bundle identifiers, executable names and stored paths are compatibility keys.
enum AppBrand {
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? "CodeMarten"
}
