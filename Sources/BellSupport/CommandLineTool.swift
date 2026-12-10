import Foundation

/// A command-line tool the app runs but does not ship, and the commands that set it up.
/// Claude Code has its own picker in settings, so it is not one of these.
public enum CommandLineTool: String, CaseIterable, Sendable {
    case git
    case glab
    case preCommit = "pre-commit"

    public var name: String { rawValue }

    /// What needs it, in one line.
    public var purpose: String {
        switch self {
        case .git: "分支、提交、推送和审查都要用"
        case .glab: "提交 MR、待我审查、发评论到 GitLab、戳一戳要用，装好后要登录公司 GitLab"
        case .preCommit: "仓库配了 .pre-commit-config.yaml 时，提交和推送前检查要用。"
            + "只装在项目 .venv 里的，在 worktree 里找不到，建议全局装一份"
        }
    }

    /// Where it is, nil when it cannot be found. pre-commit is looked up on the login
    /// shell's PATH, the one the push check runs with.
    public func locate() async -> URL? {
        switch self {
        case .git: return try? Self.gitExecutable()
        case .glab: return Self.locateGlab()
        case .preCommit:
            let path = await LoginShell.environment()["PATH"] ?? ""
            return path.split(separator: ":")
                .map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        }
    }

    /// Where `git` is, without touching `/usr/bin/git`: on a Mac without developer tools
    /// that stub asks to install them.
    public static let gitCandidates = [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ]

    public static func gitExecutable() throws -> URL {
        guard let path = gitCandidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw UserFacingError("找不到 Git。请安装 Xcode 命令行工具或 Git。")
        }
        return URL(fileURLWithPath: path)
    }

    public static func locateGlab() -> URL? {
        let paths = [
            "/opt/homebrew/bin/glab", "/usr/local/bin/glab",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/glab").path
        ]
        return paths.first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    /// The commands to paste into a terminal, one per line. An installed glab needs only
    /// the login.
    public func setupCommands(installed: Bool) -> String {
        switch self {
        case .git: "xcode-select --install"
        case .glab: installed ? "glab auth login" : "brew install glab\nglab auth login"
        case .preCommit: "brew install pre-commit"
        }
    }

    /// The tool a failure message is about, so the view can offer its setup commands.
    public static func needed(by message: String) -> CommandLineTool? {
        if message.contains("glab") { return .glab }
        if message.contains("找不到 Git") { return .git }
        return missingCommand(in: message).flatMap(CommandLineTool.init(rawValue:))
    }

    /// The command a shell or hook said it could not find: zsh's `command not found: x`,
    /// bash's `x: command not found`, and pre-commit's own hook, `` `pre-commit` not found``.
    public static func missingCommand(in output: String) -> String? {
        let patterns = [
            #/command not found: ([^\s:]+)/#,
            #/([^\s:]+): command not found/#,
            #/`([^`\s]+)` not found/#,
        ]
        for pattern in patterns {
            if let match = output.firstMatch(of: pattern) { return String(match.output.1) }
        }
        return nil
    }

    /// The message for a glab the app cannot find, the same wherever it is needed.
    public static func glabMissing(host: String? = nil) -> String {
        "需要 GitLab CLI（glab）。装好后运行 glab auth login 登录\(host.map { " " + $0 } ?? "公司 GitLab")。"
    }
}
