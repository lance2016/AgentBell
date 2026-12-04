import Foundation
import Darwin

/// The post-exit half of an update. All paths are siblings on one volume, and directory
/// renames are exclusive: an app that appears during an update is never replaced or nested.
public enum UpdateSwap {
    public static let directoryPrefix = ".CodeMarten-update-"
    public static let readyArgument = "--codemarten-update-ready"
    public static let readyFile = "startup-ready"
    public static let readyContents = "ready\n"
    public static let helperArgument = "--codemarten-update-swap"
    public static let canonicalApp = "CodeMarten.app"
    public static let legacyApp = "AgentBell.app"

    public enum Startup: Equatable {
        case ready
        case exited(Int32)
        /// LaunchServices has not reported an exit, so moving the process's bundle is unsafe.
        case unconfirmed
    }

    public enum Outcome: Int32, Equatable {
        case installed = 0
        case rolledBack = 1
        case preserved = 2
    }

    /// Migrate only the known old basename. Keep names chosen by the user.
    public static func destination(for installed: URL) -> URL {
        guard installed.lastPathComponent == legacyApp else { return installed }
        return installed.deletingLastPathComponent().appendingPathComponent(canonicalApp)
    }

    /// A case-only rename on a case-insensitive volume can resolve to the same
    /// directory until we move the original aside. A separate entry or symlink
    /// (even dangling) is always a conflict.
    public static func destinationConflicts(_ destination: URL, replacing installed: URL) -> Bool {
        guard destination.standardizedFileURL.path != installed.standardizedFileURL.path else { return false }
        var target = stat()
        let found = destination.path.withCString { lstat($0, &target) == 0 }
        guard found else { return false }
        var original = stat()
        let hasOriginal = installed.path.withCString { lstat($0, &original) == 0 }
        return !hasOriginal || (target.st_mode & S_IFMT) != S_IFDIR ||
            target.st_dev != original.st_dev || target.st_ino != original.st_ino
    }

    /// Discarding a directory here is safe only when the new bundle has proved it started
    /// (or launch was explicitly suppressed). Every other path leaves a recovery log and
    /// never deletes the previous copy if restoration fails. `duplicates` are other copies
    /// of this app beside it: set aside with the previous copy and removed with it.
    @discardableResult
    public static func apply(
        staged: URL, installed: URL, destination: URL, directory: URL,
        duplicates: [URL] = [],
        allowMissingInstalled: Bool = false,
        move: (URL, URL) throws -> Void = moveExclusively,
        launch: (URL, URL) throws -> Startup,
        reopen: (URL) -> Void
    ) -> Outcome {
        let fm = FileManager.default
        let parent = installed.deletingLastPathComponent().standardizedFileURL.path
        guard directory.lastPathComponent.hasPrefix(directoryPrefix),
              directory.deletingLastPathComponent().standardizedFileURL.path == parent,
              destination.deletingLastPathComponent().standardizedFileURL.path == parent,
              staged.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              [staged, installed, destination].allSatisfy({ $0.pathExtension == "app" }),
              duplicates.allSatisfy({
                  $0.pathExtension == "app" && $0.standardizedFileURL.path != installed.standardizedFileURL.path
                      && $0.deletingLastPathComponent().standardizedFileURL.path == parent
              }),
              fm.fileExists(atPath: staged.path)
        else { return .preserved }

        let backup = directory.appendingPathComponent("previous.app")
        let failed = directory.appendingPathComponent("failed.app")
        let ready = directory.appendingPathComponent(readyFile)
        let log = directory.appendingPathComponent("install.log")
        let hadInstalled = fm.fileExists(atPath: installed.path)
        let parking = duplicates.enumerated().map { (original: $0.element,
                                                    spot: directory.appendingPathComponent("duplicate-\($0.offset).app")) }
        var parked = 0

        func record(_ message: String) {
            let copies = parking.prefix(parked).map { "Set aside: \($0.original.path) -> \($0.spot.path)\n" }.joined()
            let text = """
            \(message)
            Previous: \(backup.path)
            Original: \(installed.path)
            Destination: \(destination.path)
            \(copies)
            """
            try? Data(text.utf8).write(to: log, options: .atomic)
        }

        /// Puts the set-aside copies back; says which one could not be.
        func unpark() -> String? {
            var failure: String?
            while parked > 0 {
                let copy = parking[parked - 1]
                do { try move(copy.spot, copy.original) }
                catch { failure = "Could not restore \(copy.original.lastPathComponent): \(error)"; break }
                parked -= 1
            }
            return failure
        }

        func keepPrevious(_ reason: String) -> Outcome {
            let failure = unpark()
            record([reason, failure].compactMap { $0 }.joined(separator: "\n"))
            if hadInstalled { reopen(installed) }
            return .preserved
        }

        guard hadInstalled || allowMissingInstalled else {
            record("The previous app disappeared before installation. Nothing was moved.")
            return .preserved
        }
        for copy in parking {
            do { try move(copy.original, copy.spot) }
            catch { return keepPrevious("Could not set aside \(copy.original.lastPathComponent). No app was replaced: \(error)") }
            parked += 1
        }
        if destinationConflicts(destination, replacing: installed) {
            return keepPrevious("The destination already exists. No app was moved.")
        }

        func rollback(_ reason: String, parkedNew: Bool) -> Outcome {
            if parkedNew {
                do { try move(destination, failed) }
                catch {
                    record("\(reason)\nCould not park the failed app: \(error)")
                    return .preserved
                }
            }
            if hadInstalled {
                do { try move(backup, installed) }
                catch {
                    record("\(reason)\nCould not restore the previous app: \(error)")
                    return .preserved
                }
            }
            if let failure = unpark() {
                record("\(reason)\n\(failure)")
                if hadInstalled { reopen(installed) }
                return .preserved
            }
            if hadInstalled { reopen(installed) }
            record("\(reason)\nRolled back; the previous app was restored if present.")
            return .rolledBack
        }

        if hadInstalled {
            do { try move(installed, backup) }
            catch { return keepPrevious("Could not create a backup. The previous app was not replaced: \(error)") }
        }

        do { try move(staged, destination) }
        catch { return rollback("Could not install the new app: \(error)", parkedNew: false) }

        let startup: Startup
        do { startup = try launch(destination, ready) }
        catch { return rollback("Could not launch the new app: \(error)", parkedNew: true) }

        switch startup {
        case .ready:
            try? fm.removeItem(at: directory)
            return .installed
        case .exited(let status):
            return rollback("The new app exited before confirming startup (\(status)).", parkedNew: true)
        case .unconfirmed:
            record("Startup did not confirm in time. The previous app was kept for manual recovery.")
            return .preserved
        }
    }

    /// Darwin's exclusive rename is necessary here: shell mv can move inside an
    /// existing destination directory (and the operation would appear successful).
    public static func moveExclusively(_ from: URL, _ to: URL) throws {
        let result = from.path.withCString { source in
            to.path.withCString { destination in
                renameatx_np(AT_FDCWD, source, AT_FDCWD, destination, UInt32(RENAME_EXCL))
            }
        }
        if result != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
        }
    }
}
