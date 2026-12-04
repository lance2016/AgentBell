import Darwin
import Foundation

/// Where an install or update lands. Every path that installs the app asks this one
/// place: the in-app update, the rename on first launch and scripts/build-app.sh.
/// The names come from the new bundle's Info.plist, so a rename is made in one file.
public struct InstallPlan: Equatable, Sendable {
    /// The copy being replaced; nil on a fresh install.
    public let installed: URL?
    public let destination: URL
    /// Other copies of this app under a known name. They are set aside during the swap
    /// and removed once the new app has started, so one copy is left, under the new name.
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

    /// `installed` is the copy that runs the update; nil for an install, which then
    /// replaces the copy under the current name, or else under an older name.
    public static func resolve(
        replacing installed: URL?, in folder: URL, brand: UpdateBrand?,
        entry: (URL) -> Entry, sameItem: (URL, URL) -> Bool
    ) throws -> InstallPlan {
        let names = brand.map { [$0.canonical] + $0.previous } ?? [UpdateSwap.canonicalApp, UpdateSwap.legacyApp]
        let known = names.map { folder.appendingPathComponent($0, isDirectory: true) }
        let current = installed ?? known.first { entry($0) == .ours }
        let destination = current.map { brand?.destination(for: $0) ?? UpdateSwap.destination(for: $0) } ?? known[0]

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

    /// Reads the folder as it is now, with the names and bundle ID of the new app.
    public static func resolve(replacing installed: URL?, in folder: URL, staged: URL) throws -> InstallPlan {
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let bundleID = info["CFBundleIdentifier"] as? String ?? ""
        return try resolve(replacing: installed, in: folder, brand: UpdateBrand(info: info),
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
