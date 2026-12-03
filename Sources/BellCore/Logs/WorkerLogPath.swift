import Foundation

/// Where robot's worker archives one conversation's logs on OSS, following its
/// `JobDatedDirFileHandler` layout and `LogUploader._oss_key`:
/// `logs/<env>[/<developer>]/<YYYYMMDD>/worker/jobs/<user>/<room>/`.
/// The files inside are named by pod and hour, so only the directory can be worked out.
/// Buckets are not part of the code: each environment's console address comes from a
/// private toolbox file (see `ToolboxConfig`).
public enum WorkerLogPath {
    /// One environment the tool offers, in the order of the picker.
    public struct Environment: Decodable, Equatable, Sendable {
        /// The `<env>` folder, such as `pre`.
        public let name: String
        /// The OSS console page for a folder, with `{path}` where the folder goes.
        public let console: String
        /// Whether keys carry a developer folder after the environment, as robot's dev does.
        public let developerFolder: Bool

        public init(name: String, console: String, developerFolder: Bool = false) {
            self.name = name
            self.console = console
            self.developerFolder = developerFolder
        }

        private enum CodingKeys: String, CodingKey { case name, console, developerFolder }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            console = try container.decode(String.self, forKey: .console)
            developerFolder = try container.decodeIfPresent(Bool.self, forKey: .developerFolder) ?? false
        }
    }

    static let pathPlaceholder = "{path}"
    /// robot's fallback when `DEVELOPER` is unset.
    public static let defaultDeveloper = "python"

    /// The room's directory, or nil when `room` is not `<user>-<id>`. `date` is read in
    /// `timeZone`, the zone the worker pods write their dated folders in.
    public static func directory(room: String, environment: Environment, date: Date, developer: String,
                                 timeZone: TimeZone = .current) -> String? {
        let room = room.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dash = room.firstIndex(of: "-"), dash != room.startIndex,
              room.index(after: dash) != room.endIndex else { return nil }
        let user = String(room[..<dash])
        var segments = ["logs", environment.name]
        if environment.developerFolder { segments.append(developerSegment(developer)) }
        segments += [day(date, timeZone: timeZone), "worker", "jobs", safeIdent(user), safeIdent(room)]
        return segments.joined(separator: "/") + "/"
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

    private static func day(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// robot's `JobDatedDirFileHandler._safe_ident`: ASCII `[\w.-]` stays, anything else
    /// (`~` included) becomes `~<hex code point>`, and a bare `.` or `..` is escaped whole.
    static func safeIdent(_ ident: String) -> String {
        let escaped = ident.unicodeScalars.map { scalar -> String in
            keeps(scalar) ? String(scalar) : "~" + String(scalar.value, radix: 16)
        }.joined()
        guard !escaped.isEmpty else { return "unknown" }
        if escaped == "." || escaped == ".." {
            return escaped.unicodeScalars.map { "~" + String($0.value, radix: 16) }.joined()
        }
        return escaped
    }

    /// robot's `_safe_segment` for `DEVELOPER`: unsafe characters become `_`.
    static func developerSegment(_ developer: String) -> String {
        let safe = developer.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
            .map { keeps($0) ? String($0) : "_" }.joined()
        if safe == "." || safe == ".." { return "_" + safe }
        return safe.isEmpty ? defaultDeveloper : safe
    }

    private static func keeps(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "_.-".unicodeScalars.contains(scalar))
    }
}
