import AppKit
import CoreServices

/// Finder, Notification Center and Login Items keep their own copy of an app's name and
/// icon. After an update, a rename or a new icon, the first launch asks them to read
/// the bundle again, so the new name and icon show without a restart or re-login.
enum AppRegistration {
    /// Also tells the setup window that LUMO ran on this Mac before.
    static let key = "registeredBundle"

    static func refreshIfChanged(_ bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        let app = bundle.bundleURL.resolvingSymlinksInPath()
        guard app.pathExtension == "app" else { return }
        let stamp = Self.stamp(for: bundle, at: app)
        guard defaults.string(forKey: key) != stamp else { return }
        // Finder redraws a bundle's icon when its date changes. The date is outside the
        // code signature; a read-only install just skips it.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: app.path)
        LSRegisterURL(app as CFURL, true)
        NSWorkspace.shared.noteFileSystemChanged(app.path)
        defaults.set(stamp, forKey: key)
    }

    /// Version, place and icon: a change to any of them is worth one refresh.
    private static func stamp(for bundle: Bundle, at app: URL) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let icon = bundle.url(forResource: "AppIcon", withExtension: "icns")
            .flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return "\(version)|\(app.path)|\(icon?.timeIntervalSince1970 ?? 0)"
    }
}
