import BellSupport
import Foundation

/// What a report session reports on. Kept in `weekly.json` in the folder the session
/// runs in, so a session resumed there can say so.
public struct WeeklyCheckout: Sendable, Equatable, Codable {
    /// "11月23日 – 11月29日".
    public var days: String?
    /// 周报 or 月报; nil in folders from before monthly reports.
    public var kind: String?
    /// The first line of the prompt AgentBell sent: it is not a question of the user's.
    public var prompt: String?

    static let fileName = "weekly.json"

    /// The folders report sessions run in, one each. Named so a resumed session lists
    /// under 周报.
    public static var root: URL {
        BellPaths.supportDirectory.appendingPathComponent("周报", isDirectory: true)
    }

    public static func isReportSession(_ path: String, root: String = root.path) -> Bool {
        let root = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root)
    }

    public init(days: String? = nil, prompt: String? = nil, kind: String? = nil) {
        self.days = days
        self.prompt = prompt
        self.kind = kind
    }

    /// The session's name until the user gives one: Claude titles no `-p` session.
    public var title: String {
        let kind = kind ?? "周报"
        return days.map { "\(kind) \($0)" } ?? kind
    }

    /// True when `prompt` is the one AgentBell sent. Claude Code folds its lines into one.
    public func isRequest(_ prompt: String) -> Bool {
        guard let sent = self.prompt, !sent.isEmpty else { return false }
        return prompt.hasPrefix(sent)
    }

    static func read(folder: String) -> WeeklyCheckout {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return WeeklyCheckout() }
        return (try? JSONDecoder().decode(WeeklyCheckout.self, from: data)) ?? WeeklyCheckout()
    }

    func write(in folder: URL) throws {
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent(Self.fileName))
    }
}
