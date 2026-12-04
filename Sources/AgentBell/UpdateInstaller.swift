import BellCore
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
        let destination: URL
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
            let brand = try await check(app, version: release.version)
            let destination = brand?.destination(for: installed) ?? UpdateSwap.destination(for: installed)
            try requireFreeDestination(destination, replacing: installed)
            return Staged(directory: directory, app: app, destination: destination)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func requireFreeDestination(_ destination: URL, replacing installed: URL) throws {
        guard !UpdateSwap.destinationConflicts(destination, replacing: installed) else {
            throw Failure(message: "旁边已有 \(destination.lastPathComponent)。请先确认要保留哪一份，再更新。")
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

        try requireFreeDestination(destination, replacing: installed)
        let directory = parent.appendingPathComponent(UpdateSwap.directoryPrefix + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        do {
            let app = directory.appendingPathComponent(brand.canonical, isDirectory: true)
            try fm.copyItem(at: installed, to: app)
            guard let version = info["CFBundleShortVersionString"] as? String,
                  try await check(app, version: version) == brand
            else { throw Failure(message: "应用内容校验失败，未改名") }
            return Staged(directory: directory, app: app, destination: destination)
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
            staged.app.path, installed.path, staged.destination.path, staged.directory.path,
            migratingBrand ? "brand-migration" : "update",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Called before NSApplication is created. Used by downloaded and developer installs.
    static func runHelper(arguments: [String]) -> Never? {
        guard arguments.first == UpdateSwap.helperArgument else { return nil }
        guard arguments.count == 7, let pid = Int32(arguments[1]), pid >= 0,
              ["update", "brand-migration", "install", "install-no-launch"].contains(arguments[6]),
              !["update", "brand-migration"].contains(arguments[6]) || pid > 0
        else { exit(64) }
        let staged = URL(fileURLWithPath: arguments[2])
        let installed = URL(fileURLWithPath: arguments[3])
        let destination = URL(fileURLWithPath: arguments[4])
        let directory = URL(fileURLWithPath: arguments[5])
        let mode = arguments[6]

        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while pid > 0 && kill(pid, 0) == 0 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { exit(2) }
            Thread.sleep(forTimeInterval: 0.15)
        }

        let result = UpdateSwap.apply(
            staged: staged, installed: installed, destination: destination, directory: directory,
            allowMissingInstalled: mode == "install" || mode == "install-no-launch",
            launch: { app, ready in mode == "install-no-launch" ? .ready : try launchAndWait(app, ready: ready) },
            reopen: { app in
                guard mode != "install-no-launch" else { return }
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = ["-a", app.path] + (mode == "brand-migration"
                    ? ["--args", skipMigrationArgument] : [])
                open.standardInput = FileHandle.nullDevice
                open.standardOutput = FileHandle.nullDevice
                open.standardError = FileHandle.nullDevice
                try? open.run()
            }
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
