/// Variables an agent's shell tool sets for itself. Launched from such a shell, the app
/// would hand them to every terminal it starts, and Claude there would lose its colours
/// (`NO_COLOR`, `TERM=dumb`) or think it runs inside another Claude (`CLAUDECODE`).
/// A launch from Finder or the Dock has none of them.
public enum InheritedEnvironment {
    static let keys: Set<String> = ["NO_COLOR", "TERM", "COLORTERM", "PAGER", "GIT_PAGER", "GH_PAGER", "CLAUDECODE"]
    static let prefixes = ["CODEX_"]

    public static func strayKeys(in environment: [String: String]) -> [String] {
        environment.keys.filter { key in keys.contains(key) || prefixes.contains { key.hasPrefix($0) } }
    }
}
