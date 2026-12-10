import BellCore
import BellSupport
import BellUI
import Darwin
import Foundation

/// Puts a downloaded release next to the installed app, and swaps it in after the app quits.
/// Staging beside the app keeps the final move on one volume, so it is a rename.
enum UpdateInstaller {
    private static let skipMigrationArgument = "--codemarten-skip-brand-migration"

    struct Failure: Error {
        let message: String
    }

    struct Staged: Sendable {
        /// Holds the unpacked app; removed after the swap.
        let directory: URL
        let app: URL
    }

    static func stage(
        _ release: Release,
        replacing installed: URL,
        progress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Staged {
        guard let archiveURL = release.archive, let signatureURL = release.signature else {
            throw Failure(message: "这个版本没有安装包，请从下载页手动安装")
        }
        let parent = installed.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw Failure(message: "没有权限替换 \(parent.path) 里的 \(AppBrand.displayName)，请从下载页手动安装")
        }

        let signature = String(decoding: try await download(signatureURL, progress: nil), as: UTF8.self)
        let archive = try await download(archiveURL, progress: progress)
        guard UpdateSignature.isValid(archive, signature: signature) else {
            throw Failure(message: "安装包签名不对，已放弃安装")
        }

        let directory = parent.appendingPathComponent(UpdateSwap.directoryPrefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let zip = directory.appendingPathComponent("update.zip")
            try archive.write(to: zip)
            try await run("/usr/bin/ditto", ["-x", "-k", zip.path, directory.path])
            try FileManager.default.removeItem(at: zip)
            let names = [UpdateSwap.canonicalApp, UpdateSwap.legacyApp, installed.lastPathComponent]
            guard let app = names.map({ directory.appendingPathComponent($0) })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) })
            else { throw Failure(message: "没有找到更新包里的应用，已放弃安装") }
            _ = try await check(app, version: release.version)
            // Fail before quitting; the helper decides again once the app has quit.
            _ = try plan(replacing: installed, staged: app)
            return Staged(directory: directory, app: app)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Removes staging folders beside `installed` that hold only a downloaded app: an update
    /// downloaded and never installed. A folder with a previous copy, a set-aside copy or an
    /// install log is kept, as it is the way back after an update went wrong; so is one made
    /// in the last hour, which a swap may still be about to use.
    static func removeAbandonedStages(beside installed: URL) {
        let cutoff = Date().addingTimeInterval(-60 * 60)
        for directory in abandonedStages(in: installed.deletingLastPathComponent(), before: cutoff) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func abandonedStages(in parent: URL, before cutoff: Date) -> [URL] {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return entries.filter { directory in
            guard directory.lastPathComponent.hasPrefix(UpdateSwap.directoryPrefix),
                  let modified = try? directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < cutoff,
                  let contents = try? fm.contentsOfDirectory(atPath: directory.path) else { return false }
            return !contents.contains { name in
                ["previous.app", "failed.app", "install.log", UpdateSwap.readyFile].contains(name)
                    || name.hasPrefix("duplicate-")
            }
        }
    }

    private static func plan(replacing installed: URL, staged: URL) throws -> InstallPlan {
        do {
            return try InstallPlan.resolve(replacing: installed, in: installed.deletingLastPathComponent(), staged: staged)
        } catch let conflict as InstallPlan.Conflict {
            throw Failure(message: "旁边的 \(conflict.name) 不是\(AppBrand.displayName)，没有替换它。请先把它移走，再更新。")
        }
    }

    /// Catch up after a previous updater installs our signed payload under its old
    /// wrapper. If it is still waiting for our startup receipt, never race its swap.
    static func prepareBrandMigration() async throws -> Staged? {
        let arguments = CommandLine.arguments
        guard !arguments.contains(skipMigrationArgument),
              let info = Bundle.main.infoDictionary,
              let brand = UpdateBrand(info: info) else { return nil }
        let installed = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let destination = brand.destination(for: installed)
        guard installed.path != destination.path else { return nil }
        let fm = FileManager.default
        let parent = installed.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path) else { return nil }
        if let flag = arguments.firstIndex(of: UpdateSwap.readyArgument),
           arguments.indices.contains(flag + 2) {
            let previousStage = URL(fileURLWithPath: arguments[flag + 1]).resolvingSymlinksInPath()
                .deletingLastPathComponent()
            if previousStage.lastPathComponent.hasPrefix(UpdateSwap.directoryPrefix),
               previousStage.deletingLastPathComponent().path == parent.path {
                for _ in 0..<40 {
                    if !fm.fileExists(atPath: previousStage.path) { break }
                    try await Task.sleep(for: .milliseconds(125))
                }
                guard !fm.fileExists(atPath: previousStage.path) else { return nil }
            }
        }

        let directory = parent.appendingPathComponent(UpdateSwap.directoryPrefix + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        do {
            let app = directory.appendingPathComponent(brand.canonical, isDirectory: true)
            try fm.copyItem(at: installed, to: app)
            guard let version = info["CFBundleShortVersionString"] as? String,
                  try await check(app, version: version) == brand
            else { throw Failure(message: "应用内容校验失败，未改名") }
            _ = try plan(replacing: installed, staged: app)
            return Staged(directory: directory, app: app)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    /// Reuses the already signed executable as a post-exit helper, without running
    /// AppKit a second time. The helper starts while this bundle is still in place.
    static func swapAfterExit(_ staged: Staged, replacing installed: URL, migratingBrand: Bool = false) throws {
        guard let executable = Bundle.main.executableURL else {
            throw Failure(message: "找不到更新助手，请手动安装")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            UpdateSwap.helperArgument, String(ProcessInfo.processInfo.processIdentifier),
            staged.app.path, installed.path, staged.directory.path,
            migratingBrand ? "brand-migration" : "update",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Called before NSApplication is created. Used by downloaded and developer installs:
    /// `<pid> <staged.app> <target> <directory> <mode>`. For an update the target is the
    /// installed app; to install or plan, it is the folder (scripts/build-app.sh).
    /// `plan` prints the destination, or why there is none, and changes nothing.
    static func runHelper(arguments: [String]) -> Never? {
        guard arguments.first == UpdateSwap.helperArgument else { return nil }
        let modes = ["update", "brand-migration", "install", "install-no-launch", "plan"]
        guard arguments.count == 6, let pid = Int32(arguments[1]), pid >= 0, modes.contains(arguments[5]),
              !["update", "brand-migration"].contains(arguments[5]) || pid > 0
        else { exit(64) }
        let staged = URL(fileURLWithPath: arguments[2])
        let target = URL(fileURLWithPath: arguments[3])
        let directory = URL(fileURLWithPath: arguments[4])
        let mode = arguments[5]
        let updating = mode == "update" || mode == "brand-migration"

        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while pid > 0 && kill(pid, 0) == 0 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { exit(2) }
            Thread.sleep(forTimeInterval: 0.15)
        }

        func reopen(_ app: URL) {
            guard mode != "install-no-launch" else { return }
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-a", app.path] + (mode == "brand-migration" ? ["--args", skipMigrationArgument] : [])
            open.standardInput = FileHandle.nullDevice
            open.standardOutput = FileHandle.nullDevice
            open.standardError = FileHandle.nullDevice
            try? open.run()
        }

        let plan: InstallPlan
        do {
            plan = try InstallPlan.resolve(replacing: updating ? target : nil,
                                           in: updating ? target.deletingLastPathComponent() : target, staged: staged)
        } catch {
            let name = (error as? InstallPlan.Conflict)?.name ?? "the destination"
            let reason = "\(name) is not this app; nothing was replaced.\n"
            FileHandle.standardError.write(Data(reason.utf8))
            if mode != "plan" {
                try? Data(reason.utf8).write(to: directory.appendingPathComponent("install.log"), options: .atomic)
                if updating { reopen(target) }
            }
            exit(mode == "plan" ? 65 : UpdateSwap.Outcome.preserved.rawValue)
        }
        if mode == "plan" {
            print(plan.destination.path)
            exit(0)
        }

        let result = UpdateSwap.apply(
            staged: staged, installed: plan.installed ?? plan.destination, destination: plan.destination,
            directory: directory, duplicates: plan.duplicates,
            allowMissingInstalled: !updating,
            launch: { app, ready in mode == "install-no-launch" ? .ready : try launchAndWait(app, ready: ready) },
            reopen: reopen
        )
        exit(result.rawValue)
    }

    private static func launchAndWait(_ app: URL, ready: URL) throws -> UpdateSwap.Startup {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // -W waits until the launched app exits. Don't force a second instance: if
        // someone already opened it, wait conservatively and keep the backup.
        open.arguments = ["-W", "-a", app.path, "--args", UpdateSwap.readyArgument, ready.path, app.path]
        open.standardInput = FileHandle.nullDevice
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try open.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        var readySince: TimeInterval?
        while ProcessInfo.processInfo.systemUptime < deadline {
            if !open.isRunning { return .exited(open.terminationStatus) }
            let now = ProcessInfo.processInfo.systemUptime
            if let readySince, now - readySince >= 0.8 { return .ready }
            if readySince == nil, (try? String(contentsOf: ready, encoding: .utf8)) == UpdateSwap.readyContents {
                readySince = now
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return !open.isRunning ? .exited(open.terminationStatus) : .unconfirmed
    }

    /// The new instance alone receives this launch argument. Send the acknowledgement
    /// only after startup, and write only to the unique staging directory beside us.
    static func confirmStartup(arguments: [String]) {
        guard let flag = arguments.firstIndex(of: UpdateSwap.readyArgument),
              arguments.indices.contains(flag + 2)
        else { return }
        let url = URL(fileURLWithPath: arguments[flag + 1]).resolvingSymlinksInPath()
        let directory = url.deletingLastPathComponent()
        let launchedApp = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let expectedApp = URL(fileURLWithPath: arguments[flag + 2]).resolvingSymlinksInPath()
        let parent = launchedApp.deletingLastPathComponent()
        guard launchedApp.path == expectedApp.path,
              url.lastPathComponent == UpdateSwap.readyFile,
              directory.lastPathComponent.hasPrefix(UpdateSwap.directoryPrefix),
              directory.deletingLastPathComponent().path == parent.path,
              FileManager.default.fileExists(atPath: directory.path)
        else { return }
        try? Data(UpdateSwap.readyContents.utf8).write(to: url, options: .atomic)
    }

    private static func download(_ url: URL, progress: (@Sendable (Double?) -> Void)?) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: "下载没有完成，检查网络后再试一次")
        }
        let total = response.expectedContentLength
        var data = Data()
        if total > 0 { data.reserveCapacity(Int(total)) }
        var reported = -1
        for try await byte in bytes {
            data.append(byte)
            guard let progress, total > 0 else { continue }
            let percent = Int(Int64(data.count) * 100 / total)
            if percent != reported {
                reported = percent
                progress(Double(percent) / 100)
            }
        }
        return data
    }

    /// The unpacked app must match our stable bundle ID, the release version and its signature.
    private static func check(_ app: URL, version: String) async throws -> UpdateBrand? {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == version
        else { throw Failure(message: "安装包内容不对，已放弃安装") }
        try await run("/usr/bin/codesign", ["--verify", "--strict", app.path], failure: "安装包签名校验没通过，已放弃安装")
        let brand = UpdateBrand(info: info)
        if brand == nil && (info[UpdateBrand.basenameKey] != nil || info[UpdateBrand.previousNamesKey] != nil) {
            throw Failure(message: "安装包的应用名称无效，已放弃安装")
        }
        return brand
    }

    private static func run(_ tool: String, _ arguments: [String], failure: String = "安装包解压失败") async throws {
        let output = try await ProcessRunner.run(URL(fileURLWithPath: tool), arguments: arguments, timeout: 60)
        guard output.exitCode == 0 else { throw Failure(message: failure) }
    }
}
