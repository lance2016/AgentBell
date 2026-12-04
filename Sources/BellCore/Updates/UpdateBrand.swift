import Foundation

/// Embedded in the signed app, independent of the immutable updater ZIP wrappers.
public struct UpdateBrand: Sendable, Equatable {
    public static let basenameKey = "AgentBellCanonicalAppBasename"
    public static let previousNamesKey = "AgentBellPreviousAppBasenames"
    public let canonical: String
    public let previous: [String]

    public init?(info: [String: Any]) {
        guard let canonical = info[Self.basenameKey] as? String,
              let previous = info[Self.previousNamesKey] as? [String],
              Self.valid(canonical), previous.allSatisfy(Self.valid) else { return nil }
        self.canonical = canonical
        self.previous = previous
    }

    public func destination(for installed: URL) -> URL {
        guard previous.contains(installed.lastPathComponent), installed.lastPathComponent != canonical else {
            return installed
        }
        return installed.deletingLastPathComponent().appendingPathComponent(canonical, isDirectory: true)
    }

    private static func valid(_ name: String) -> Bool {
        name.hasSuffix(".app") && name.count > 4 && !name.hasPrefix(".") && name.utf8.count <= 255 &&
        !name.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || "/:\\".unicodeScalars.contains($0)
        }
    }
}
