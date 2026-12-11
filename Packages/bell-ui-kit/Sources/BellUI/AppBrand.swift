import Foundation

/// The host app's name as people see it. Bundle identifiers, executable names and stored
/// paths are compatibility keys and never follow it.
public enum AppBrand {
    public static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? "LUMO"
}
