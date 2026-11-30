import Foundation

/// Where a live session runs, as the rows name it: one of the terminals AgentBell can
/// focus, VS Code (its Claude Code extension or its integrated terminal), or anything else.
public enum SessionHost: String, Sendable, Equatable {
    case terminal
    case vscode
    case other

    public static let vscodeBundleID = "com.microsoft.VSCode"

    public init(bundleID: String?) {
        if let bundleID, TerminalApp(bundleID: bundleID) != nil {
            self = .terminal
        } else if bundleID == Self.vscodeBundleID {
            self = .vscode
        } else {
            self = .other
        }
    }

    public var title: String {
        switch self {
        case .terminal: "终端"
        case .vscode: "VS Code"
        case .other: "其它"
        }
    }

    /// What a click on the row does, in its words.
    public var backTitle: String {
        switch self {
        case .terminal: "回到终端"
        case .vscode: "回到 VS Code"
        case .other: "回到应用"
        }
    }

    public var symbol: String {
        switch self {
        case .terminal: "terminal"
        case .vscode: "chevron.left.forwardslash.chevron.right"
        case .other: "macwindow"
        }
    }
}

/// One VS Code window as the Claude Code extension announces it in `~/.claude/ide`.
/// `pid` is VS Code's main process, the same for all its windows; the folders tell them apart.
public struct IDEWindow: Decodable, Sendable, Equatable {
    public let pid: Int32
    public let workspaceFolders: [String]

    public init(pid: Int32, workspaceFolders: [String]) {
        self.pid = pid
        self.workspaceFolders = workspaceFolders
    }

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/ide")
    }

    /// The windows of the app whose main process is `pid`. A lock that does not parse is
    /// skipped: an unknown window only makes the jump more careful.
    public static func load(pid: Int32, from directory: URL = directory) -> [IDEWindow] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "lock" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(IDEWindow.self, from: data)
        }
        .filter { $0.pid == pid }
    }
}

/// How to go back to a session in VS Code, from what can be known for sure. A session
/// opened in the wrong window would be resumed there a second time, so anything short of
/// certain leaves the jump to the user.
public enum IDEJump: Equatable, Sendable {
    /// One window: open the extension's own tab for the session.
    case openSession
    /// One window, the session in its integrated terminal: bring VS Code forward.
    case activate
    /// Several windows, one holding the session's folder: bring that window forward.
    case openFolder(String)
    /// The window is not known for sure.
    case unsure

    /// - Parameter hasTTY: the session runs in a terminal, not in the extension's panel.
    public static func plan(hasTTY: Bool, cwd: String, windows: [IDEWindow]) -> IDEJump {
        if windows.count == 1 { return hasTTY ? .activate : .openSession }
        let holding = windows.filter { window in
            window.workspaceFolders.contains { folder in cwd == folder || cwd.hasPrefix(folder + "/") }
        }
        // A workspace of several folders is not reopened by any one of them.
        guard holding.count == 1, let window = holding.first, window.workspaceFolders.count == 1 else {
            return .unsure
        }
        return .openFolder(window.workspaceFolders[0])
    }

    /// The extension's link that opens, or brings forward, a session's tab.
    public static func sessionURL(_ sessionID: String) -> URL? {
        var components = URLComponents()
        components.scheme = "vscode"
        components.host = "anthropic.claude-code"
        components.path = "/open"
        components.queryItems = [URLQueryItem(name: "session", value: sessionID)]
        return components.url
    }
}
