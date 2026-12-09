import Foundation

/// Where robot archives one conversation's logs on OSS, following its
/// `JobDatedDirFileHandler` layout and `LogUploader._oss_key`:
/// `logs/<env>/<YYYYMMDD>/<service>/jobs/<device>/<room>/` for the worker, which tags its
/// records with the room, and `logs/<env>/<YYYYMMDD>/<service>/global/` for api and
/// scheduler, which do not. Files inside are named by pod and hour, so only the folder
/// can be worked out. Buckets are not part of the code: each environment's console
/// address comes from a private toolbox file (see `ToolboxConfig`).
public enum WorkerLogPath {
    /// One environment the tool offers, in the order of the picker.
    public struct Environment: Codable, Equatable, Sendable {
        /// The `<env>` folder, such as `pre`.
        public let name: String
        /// The OSS console page for a folder, with `{path}` where the folder goes.
        public let console: String

        public init(name: String, console: String) {
            self.name = name
            self.console = console
        }
    }

    /// The services that upload logs, each under a folder named after its `APP_NAME`.
    public enum Service: String, CaseIterable, Sendable {
        case worker, api, scheduler

        /// Only the worker sets the room and device on its records (worker/entrypoint),
        /// so only it has a folder per conversation.
        public var perRoom: Bool { self == .worker }
    }

    /// A room as api's `_cloud_channel_for` names it: the device id, a hyphen and the
    /// session's 22-character base62 id, such as `53516160-6dxsa53YwgLc3Nw9LG1EJl`.
    /// Device ids are numbers of no fixed length: most have 8 digits, some 7.
    public struct Room: Equatable, Sendable {
        public let device: String
        public let name: String

        /// Nil unless `text` is a numeric device id, `-` and a 22-character base62 id.
        public init?(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let match = text.wholeMatch(of: /([0-9]+)-[0-9A-Za-z]{22}/) else { return nil }
            device = String(match.1)
            name = text
        }
    }

    /// robot dates its folders in China time (`_cn_localtime`), wherever the reader is.
    public static let folderTimeZone = TimeZone(identifier: "Asia/Shanghai")!
    static let pathPlaceholder = "{path}"

    public static func directory(service: Service, room: Room, environment: Environment, day: String) -> String {
        let tail = service.perRoom ? "jobs/\(room.device)/\(room.name)" : "global"
        return "logs/\(environment.name)/\(day)/\(service.rawValue)/\(tail)/"
    }

    /// The date folder for the day `date` shows in `calendar`, the one a date picker uses.
    public static func day(_ date: Date, in calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// A date `calendar` shows as today's date in China, the folder new logs go to.
    public static func todayInChina(now: Date = Date(), calendar: Calendar = .current) -> Date {
        var china = Calendar(identifier: .gregorian)
        china.timeZone = folderTimeZone
        let parts = china.dateComponents([.year, .month, .day], from: now)
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12)) ?? now
    }

    /// The environment's console page for `directory`; nil when its address has no
    /// `{path}` or is not an http(s) URL.
    public static func consoleURL(directory: String, environment: Environment) -> URL? {
        guard environment.console.contains(pathPlaceholder) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let path = directory.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: environment.console.replacingOccurrences(of: pathPlaceholder, with: path)),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return nil }
        return url
    }
}
