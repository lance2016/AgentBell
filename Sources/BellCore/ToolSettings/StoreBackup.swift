import Foundation

/// A tool's saved file that no longer reads: kept beside it under a new name, so starting
/// over loses nothing the user could still recover by hand.
public enum StoreBackup {
    /// Renames `file` to "<name> (unreadable <time>).<ext>" in the same folder.
    public static func moveAside(_ file: URL, at date: Date = Date()) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = file.deletingPathExtension().lastPathComponent
        let backup = file.deletingLastPathComponent()
            .appendingPathComponent("\(name) (unreadable \(formatter.string(from: date)))")
            .appendingPathExtension(file.pathExtension)
        return (try? FileManager.default.moveItem(at: file, to: backup)) != nil
    }
}
