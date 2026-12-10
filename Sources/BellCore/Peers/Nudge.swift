import BellSupport
import Foundation

/// One 戳一戳, sent or received.
public struct NudgeNote: Sendable, Equatable, Codable {
    public let mergeRequest: String
    /// Sent: the colleague's device id. Received: the sender's name.
    public let person: String
    /// Received: the sender's device id, which their caps go by: a name can change.
    /// Nil in notes from before it was kept.
    public let senderID: String?
    public let at: Date
    /// Received: whether it rang, or was only counted. Sent: always true.
    public let rang: Bool

    public init(mergeRequest: String, person: String, senderID: String? = nil, at: Date, rang: Bool = true) {
        self.mergeRequest = mergeRequest
        self.person = person
        self.senderID = senderID
        self.at = at
        self.rang = rang
    }
}

/// The nudges of the last day, both ways.
public struct NudgeRecord: Sendable, Equatable, Codable {
    public var sent: [NudgeNote] = []
    public var received: [NudgeNote] = []

    public init(sent: [NudgeNote] = [], received: [NudgeNote] = []) {
        self.sent = sent
        self.received = received
    }

    /// How often `mergeRequest` was nudged in the last day, and by whom, latest first.
    public func received(for mergeRequest: String, now: Date = Date()) -> [NudgeNote] {
        NudgePolicy.recent(received, now: now)
            .filter { NudgePolicy.same($0.mergeRequest, mergeRequest) }
            .sorted { $0.at > $1.at }
    }
}

/// How often a nudge may go and may ring, so nobody is nagged. Both ends apply their
/// own half: the receiver cannot count on the sender's copy.
public enum NudgePolicy {
    /// Between two nudges of one MR to one colleague; within it a received one only counts.
    public static let cooldown: TimeInterval = 30 * 60
    public static let day: TimeInterval = 24 * 3600
    /// Nudges of one MR to one colleague a day.
    public static let perColleagueAndMR = 3
    /// Nudges from one colleague that ring a day; the rest only count.
    public static let ringsPerSender = 5

    /// Nil when a nudge of `mergeRequest` may go to `device` now, else when it may.
    public static func nextAllowed(_ sent: [NudgeNote], mergeRequest: String, to device: String,
                                   now: Date = Date()) -> Date? {
        let earlier = recent(sent, now: now)
            .filter { $0.person == device && same($0.mergeRequest, mergeRequest) }
            .map(\.at).sorted()
        if earlier.count >= perColleagueAndMR, let first = earlier.first { return first.addingTimeInterval(day) }
        if let last = earlier.last, now.timeIntervalSince(last) < cooldown { return last.addingTimeInterval(cooldown) }
        return nil
    }

    /// When a nudge may go again, from `nextAllowed`: 10:00 today, 明天 10:00 after a
    /// day's nudges are used up. It is never further off than a day.
    public static func waitText(until next: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: next)
        return calendar.isDate(next, inSameDayAs: now) ? time : "明天 " + time
    }

    /// Whether a nudge of `mergeRequest` from `sender` (their device id, else their name)
    /// rings now, or is only counted.
    public static func rings(_ received: [NudgeNote], mergeRequest: String, from sender: String,
                             now: Date = Date()) -> Bool {
        let rung = recent(received, now: now).filter(\.rang)
        if rung.contains(where: { same($0.mergeRequest, mergeRequest) && now.timeIntervalSince($0.at) < cooldown }) {
            return false
        }
        return rung.filter { ($0.senderID ?? $0.person) == sender }.count < ringsPerSender
    }

    static func recent(_ notes: [NudgeNote], now: Date) -> [NudgeNote] {
        notes.filter { now.timeIntervalSince($0.at) < day }
    }

    /// Two links to one MR, whatever page of it they open.
    public static func same(_ a: String, _ b: String) -> Bool {
        guard case .mergeRequest(let project?, let iid) = try? ReviewRequest.parse(a) else { return a == b }
        return (try? ReviewRequest.parse(b)) == .mergeRequest(project: project, iid: iid)
    }
}

/// The nudges of the last day, in one small file beside the inbox.
public struct NudgeLog: Sendable {
    public let file: URL

    public static var defaultFile: URL {
        BellPaths.supportDirectory.appendingPathComponent("Nudges.json")
    }

    public init(file: URL = NudgeLog.defaultFile) {
        self.file = file
    }

    public func load() -> NudgeRecord {
        guard let data = try? Data(contentsOf: file),
              let record = try? PeerCoding.decoder.decode(NudgeRecord.self, from: data) else { return NudgeRecord() }
        return record
    }

    /// Adds a note, drops those over a day old, and returns what is kept.
    @discardableResult
    public func add(sent: NudgeNote? = nil, received: NudgeNote? = nil, now: Date = Date()) throws -> NudgeRecord {
        var record = load()
        record.sent = NudgePolicy.recent(record.sent + [sent].compactMap { $0 }, now: now)
        record.received = NudgePolicy.recent(record.received + [received].compactMap { $0 }, now: now)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PeerCoding.encoder.encode(record).write(to: file, options: .atomic)
        return record
    }
}

/// An MR to nudge about: what the sender's 戳一下 reads from GitLab.
public struct NudgeTarget: Sendable, Equatable {
    public struct Reviewer: Sendable, Equatable {
        public let name: String
        public let username: String
        /// `name（username）`, the way report headers write people.
        public var text: String { name.isEmpty || name == username ? username : "\(name)（\(username)）" }
        public var displayName: String { name.isEmpty ? username : name }
    }

    public let url: String
    public let title: String
    public let head: String
    public let reviewers: [Reviewer]

    /// Asks GitLab for the MR's reviewers and latest commit. Only reads.
    public static func load(_ url: String) async throws -> NudgeTarget {
        guard case .mergeRequest(let project?, let iid) = try? ReviewRequest.parse(url) else {
            throw UserFacingError("MR 链接不是可识别的 GitLab 地址。")
        }
        guard let glab = CommandLineTool.locateGlab() else {
            throw UserFacingError(CommandLineTool.glabMissing(host: project.host))
        }
        guard let data = try? await AssignedReviews.run(glab, project.host,
                                                        "projects/\(project.apiPath)/merge_requests/\(iid)"),
              let target = decode(data) else {
            throw UserFacingError("查不到这个 MR 的审查人。请检查公司网络和 glab 登录状态（\(project.host)）。")
        }
        return target
    }

    static func decode(_ data: Data) -> NudgeTarget? {
        struct Person: Decodable {
            let username: String
            let name: String?
        }
        struct MergeRequest: Decodable {
            let web_url: String
            let title: String
            let sha: String?
            let reviewers: [Person]?
        }
        guard let body = try? JSONDecoder().decode(MergeRequest.self, from: data) else { return nil }
        return NudgeTarget(url: body.web_url, title: body.title, head: body.sha ?? "",
                           reviewers: (body.reviewers ?? []).map { Reviewer(name: $0.name ?? "", username: $0.username) })
    }
}
