import BellSupport
import Foundation

/// What the app keeps on disk, so restarting it forgets neither which session waits
/// for you or just finished, nor which sessions closed lately.
public enum SavedState {
    public static var roundsFile: URL { BellPaths.supportDirectory.appendingPathComponent("rounds.json") }
    public static var sessionsFile: URL { BellPaths.supportDirectory.appendingPathComponent("sessions.json") }
    /// Names given to sessions in AgentBell, by session id.
    public static var titlesFile: URL { BellPaths.supportDirectory.appendingPathComponent("titles.json") }

    private static let log = AppLog("state")

    /// Nil when there is no file or it cannot be read: polling fills in. A file that is
    /// there but does not read is renamed `….corrupted-<time>` first, so the next save
    /// does not overwrite what it held, such as the names given to sessions.
    public static func load<Value: Decodable>(_ type: Value.Type, from file: URL) -> Value? {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            setAside(file, after: error)
            return nil
        }
    }

    /// Renames a file that is there but does not read to `….corrupted-<time>`, so whatever
    /// is saved next does not overwrite it.
    static func setAside(_ file: URL, after error: Error) {
        let aside = file.appendingPathExtension("corrupted-\(Int(Date().timeIntervalSince1970))")
        let moved = (try? FileManager.default.moveItem(at: file, to: aside)) != nil
        log.error("\(file.lastPathComponent) did not read (\(error.localizedDescription)); "
                  + (moved ? "kept as \(aside.lastPathComponent)" : "could not set it aside"))
    }

    public static func save<Value: Encodable>(_ value: Value, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic])
    }
}
