import AppKit
import BellSupport
import Security

/// One-off move from the app's previous identity to LUMO, run once before anything reads
/// the support folder, the defaults or the Keychain. The only place the old names appear.
/// Delete this file (and its call in main.swift) in 2.54, once every copy has moved.
enum LegacyMigration {
    private static let oldBundleID = "com.agentbell.AgentBell"
    private static let oldFolder = "AgentBell"
    private static let oldHook = "agent-bell-hook"
    private static let oldName = "麦麦"

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var oldSupport: URL { home.appendingPathComponent("Library/Application Support/\(oldFolder)") }

    /// Runs only while the old support folder exists and the new one does not.
    static func runIfNeeded() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: oldSupport.path), !fm.fileExists(atPath: BellPaths.supportDirectory.path),
              let newBundleID = Bundle.main.bundleIdentifier, newBundleID != oldBundleID else { return }
        let log = AppLog("migration")
        quitOldApp()
        do {
            try fm.moveItem(at: oldSupport, to: BellPaths.supportDirectory)
            // The old hook program and socket; the hooks point at the new copy below.
            try? fm.removeItem(at: BellPaths.supportDirectory.appendingPathComponent("bin/\(oldHook)"))
            try? fm.removeItem(at: BellPaths.socket)
        } catch {
            log.error("moving the support folder failed: \(String(describing: error))")
            return
        }
        let oldLogs = home.appendingPathComponent("Library/Logs/\(oldFolder)")
        let newLogs = home.appendingPathComponent("Library/Logs/LUMO")
        if !fm.fileExists(atPath: newLogs.path) { try? fm.moveItem(at: oldLogs, to: newLogs) }
        copyDefaults()
        copyKeychainItems(to: newBundleID, log: log)
        repointHooks(log: log)
        trashOldApp(log: log)
        log.info("moved data from the previous app")
    }

    /// The old app would keep its hooks and notifications going next to this one, and
    /// write into the folder being moved. Forced after a while: this launch is the only
    /// chance to move, as it creates the new folder either way.
    private static func quitOldApp() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: oldBundleID)
        running.forEach { $0.terminate() }
        func wait(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while running.contains(where: { !$0.isTerminated }) && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
        }
        wait(5)
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        wait(2)
    }

    /// Every preference, except the ones tied to the old run: its registration stamp, its
    /// running flag (it was just quit) and window frames saved under old names. Rewritten
    /// bot prompts take the new names: the persona is the pet, LUMI; elsewhere the old name
    /// meant the app.
    private static func copyDefaults() {
        let domain = oldBundleID as CFString
        guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String],
              let values = CFPreferencesCopyMultiple(keys as CFArray, domain, kCFPreferencesCurrentUser,
                                                     kCFPreferencesAnyHost) as? [String: Any] else { return }
        let defaults = UserDefaults.standard
        for (key, value) in values where !["registeredBundle", "app.running", "entry.desktopRole"].contains(key)
            && !key.hasPrefix("NSWindow Frame") && !key.hasPrefix("NSSplitView") {
            if let text = value as? String, key == "feishu.chat.persona" || key.hasPrefix("feishu.chat.prompt.") {
                let name = key == "feishu.chat.persona" ? DesktopMascot.name : "LUMO"
                defaults.set(text.replacingOccurrences(of: oldName, with: name), forKey: key)
            } else {
                defaults.set(value, forKey: key)
            }
        }
    }

    /// Feishu and key-vault secrets live under services named after the bundle ID. Reading
    /// each old item may ask the user once, as it belongs to the old app.
    private static func copyKeychainItems(to newBundleID: String, log: AppLog) {
        let search: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecMatchLimit as String: kSecMatchLimitAll,
                                     kSecReturnAttributes as String: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess,
              let items = found as? [[String: Any]] else { return }
        for item in items {
            guard let service = item[kSecAttrService as String] as? String, service.hasPrefix(oldBundleID + "."),
                  let account = item[kSecAttrAccount as String] as? String else { continue }
            var data: CFTypeRef?
            let read: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: service, kSecAttrAccount as String: account,
                                       kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
            guard SecItemCopyMatching(read as CFDictionary, &data) == errSecSuccess, let secret = data as? Data else {
                log.warning("could not read a Keychain item to move: \(service)")
                continue
            }
            var copy: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: newBundleID + service.dropFirst(oldBundleID.count),
                                       kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
                                       kSecValueData as String: secret]
            if let label = item[kSecAttrLabel as String] as? String { copy[kSecAttrLabel as String] = label }
            let status = SecItemAdd(copy as CFDictionary, nil)
            if status != errSecSuccess && status != errSecDuplicateItem {
                log.warning("could not save a moved Keychain item: \(status)")
            }
        }
    }

    /// The old hook command differs from the new one only by the program's path, so the
    /// hooks keep their place in Claude Code's settings and count as connected.
    private static func repointHooks(log: AppLog) {
        let url = BellPaths.claudeSettings
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let old = oldSupport.appendingPathComponent("bin/\(oldHook)").path
        guard text.contains(old) else { return }
        do {
            try text.replacingOccurrences(of: old, with: BellPaths.installedHook.path)
                .write(to: url, atomically: true, encoding: .utf8)
        } catch {
            log.error("repointing the hooks failed: \(String(describing: error))")
        }
    }

    /// Left in place, the old app would start again at login and bring its hooks back.
    /// Only installed copies: builds in source folders are left alone.
    private static func trashOldApp(log: AppLog) {
        let folders = ["/Applications/", home.appendingPathComponent("Applications").path + "/"]
        for app in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: oldBundleID)
        where folders.contains(where: { app.resolvingSymlinksInPath().path.hasPrefix($0) }) {
            do { try FileManager.default.trashItem(at: app, resultingItemURL: nil) }
            catch { log.warning("could not move the previous app to the Trash: \(app.path)") }
        }
    }
}
