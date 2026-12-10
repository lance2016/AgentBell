import Foundation

/// The user's login shell, for commands written for a terminal: the repository's own
/// check, and git hooks that call tools found only on the shell's PATH.
public enum LoginShell {
    static var shell: URL {
        let path = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: path) ? path : "/bin/zsh")
    }

    /// `command` as typed, in an interactive login shell so the PATH matches a terminal.
    public static func run(_ command: String, in directory: URL, environment extra: [String: String] = [:],
                           timeout: TimeInterval) async throws -> ProcessOutput {
        let environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        return try await ProcessRunner.run(shell, arguments: ["-ilc", command], environment: environment,
                                           timeout: timeout, currentDirectory: directory)
    }

    /// This process's environment with the login shell's PATH, read once.
    public static func environment() async -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if let path = await loginPath.value { environment["PATH"] = path }
        return environment
    }

    private static let marker = "__AGENTBELL_PATH__"
    private static let loginPath = Task<String?, Never> {
        let script = "printf '\(marker)%s\(marker)' \"$PATH\""
        guard let output = try? await ProcessRunner.run(shell, arguments: ["-ilc", script], timeout: 10),
              output.exitCode == 0 else { return nil }
        return path(in: String(decoding: output.standardOutput, as: UTF8.self))
    }

    /// The variables that set a proxy for command-line tools.
    public static let proxyNames = ["https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY",
                                    "all_proxy", "ALL_PROXY", "no_proxy", "NO_PROXY"]

    /// The proxy variables a terminal would have, read afresh each time. Only those names
    /// are printed, so nothing else from the shell's environment is read.
    public static func proxyVariables() async -> [String: String] {
        let script = "printf '\(marker)'; for n in \(proxyNames.joined(separator: " ")); do "
            + #"v=$(printenv "$n") && printf '%s=%s\n' "$n" "$v"; done; "#
            + "printf '\(marker)'"
        guard let output = try? await ProcessRunner.run(shell, arguments: ["-ilc", script], timeout: 10),
              output.exitCode == 0 else { return [:] }
        return variables(in: String(decoding: output.standardOutput, as: UTF8.self))
    }

    /// `name=value` lines between the markers.
    static func variables(in printed: String) -> [String: String] {
        let parts = printed.components(separatedBy: marker)
        guard parts.count >= 3 else { return [:] }
        var variables: [String: String] = [:]
        for line in parts[1].split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { variables[String(pair[0])] = String(pair[1]) }
        }
        return variables
    }

    /// The PATH between the markers, whatever the shell's startup files printed around it.
    static func path(in printed: String) -> String? {
        let parts = printed.components(separatedBy: marker)
        guard parts.count >= 3, !parts[1].isEmpty else { return nil }
        return parts[1]
    }
}
