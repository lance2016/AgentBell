import Foundation

/// Where AgentBell keeps its own files.
public enum BellPaths {
    public static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentBell")
    }

    public static var socket: URL { supportDirectory.appendingPathComponent("hooks.sock") }

    /// The hook program's stable copy. Claude Code's settings point here, so moving or
    /// rebuilding the app never breaks the hooks.
    public static var installedHook: URL { supportDirectory.appendingPathComponent("bin/agent-bell-hook") }

    public static var claudeSettings: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }
}
