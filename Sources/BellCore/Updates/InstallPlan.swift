import Darwin
import Foundation

/// Where an install or update lands. Every path that installs the app asks this one
/// place: the in-app update and scripts/build-app.sh. The name is the new bundle's own.
public struct InstallPlan: Equatable, Sendable {
    /// The copy being replaced; nil on a fresh install.
    public let installed: URL?
    public let destination: URL
    /// Another copy of this app under its own name, when the one replaced has a name the
    /// user gave it. Set aside during the swap and removed once the new app has started.
    public let duplicates: [URL]

    public enum Entry: Equatable, Sendable {
        case missing
        /// A real bundle directory with our bundle ID.
        case ours
        /// Anything else: another app, a symlink, a file.
        case foreign
    }

    /// The destination holds something that is not this app. It is never replaced.
    public struct Conflict: Error, Equatable {
        public let name: String
    }

    /// `installed` is the copy that runs the update and keeps its name; nil for an install,
    /// which then replaces the copy named `appName`.
    public static func resolve(
        replacing installed: URL?, in folder: URL, appName: String,
        entry: (URL) -> Entry, sameItem: (URL, URL) -> Bool
    ) throws -> InstallPlan {
        let known = [folder.appendingPathComponent(appName, isDirectory: true)]
        let current = installed ?? known.first { entry($0) == .ours }
        let destination = current ?? known[0]

        // A case-only rename on a case-insensitive volume names the same directory.
        func isCurrent(_ url: URL) -> Bool {
            guard let current else { return false }
            return current.standardizedFileURL.path == url.standardizedFileURL.path || sameItem(current, url)
        }
        if !isCurrent(destination), entry(destination) == .foreign {
            throw Conflict(name: destination.lastPathComponent)
        }
        var duplicates: [URL] = []
        for url in known where !isCurrent(url) && entry(url) == .ours
            && !duplicates.contains(where: { sameItem($0, url) }) {
            duplicates.append(url)
        }
        return InstallPlan(installed: current, destination: destination, duplicates: duplicates)
    }

    /// Reads the folder as it is now, with the name and bundle ID of the new app.
    public static func resolve(replacing installed: URL?, in folder: URL, staged: URL) throws -> InstallPlan {
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let bundleID = info["CFBundleIdentifier"] as? String ?? ""
        return try resolve(replacing: installed, in: folder, appName: staged.lastPathComponent,
                           entry: entry(bundleID: bundleID), sameItem: sameItem)
    }

    public static func entry(bundleID: String) -> (URL) -> Entry {
        { url in
            var info = stat()
            guard url.path.withCString({ lstat($0, &info) }) == 0 else { return .missing }
            guard !bundleID.isEmpty, info.st_mode & S_IFMT == S_IFDIR,
                  let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                  plist["CFBundleIdentifier"] as? String == bundleID
            else { return .foreign }
            return .ours
        }
    }

    public static func sameItem(_ first: URL, _ second: URL) -> Bool {
        var a = stat()
        var b = stat()
        guard first.path.withCString({ lstat($0, &a) }) == 0,
              second.path.withCString({ lstat($0, &b) }) == 0 else { return false }
        return a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }
}
