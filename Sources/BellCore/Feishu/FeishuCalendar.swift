import Foundation

/// A person's own meetings, read from their primary Feishu calendar with their own grant:
/// the requests, Feishu's replies, the range the model asks for and what it gets back.
public enum FeishuCalendar {
    /// Feishu refuses a range of 40 days or more.
    public static let maxDays = 31

    /// One meeting as the person sees it in their calendar.
    public struct Meeting: Equatable, Sendable {
        public enum Response: String, Sendable {
            case accepted, tentative, pending
        }

        public let id: String
        public let title: String
        public let start: Date
        public let end: Date
        public let allDay: Bool
        public let location: String
        public let organizer: String
        /// The video meeting's join link, if it has one.
        public let meetingURL: String
        /// Opens the event in Feishu.
        public let appLink: String
        public let response: Response

        public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, location: String = "",
                    organizer: String = "", meetingURL: String = "", appLink: String = "", response: Response = .accepted) {
            self.id = id
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.location = location
            self.organizer = organizer
            self.meetingURL = meetingURL
            self.appLink = appLink
            self.response = response
        }
    }

    /// The days asked about, from `start` up to, not including, `end`.
    public struct Range: Equatable, Sendable {
        public let start: Date
        public let end: Date

        public init(start: Date, end: Date) {
            self.start = start
            self.end = end
        }

        /// The whole of the day `date` falls in.
        public static func day(of date: Date, calendar: Calendar = .current) -> Range {
            let start = calendar.startOfDay(for: date)
            return Range(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)
        }
    }

    // MARK: Requests

    /// `POST /open-apis/calendar/v4/calendars/primary`: the caller's own calendar.
    public static func primaryRequest(token: String) -> URLRequest {
        FeishuAPI.request("POST", "open-apis/calendar/v4/calendars/primary", body: [:], token: token)
    }

    public static func parsePrimaryID(_ data: Data, status: Int) throws -> String {
        let calendars = try FeishuAPI.parseReply(data, status: status)["calendars"] as? [[String: Any]] ?? []
        let id = calendars.lazy.compactMap { ($0["calendar"] as? [String: Any])?["calendar_id"] as? String }.first ?? ""
        guard !id.isEmpty else { throw FeishuAPI.Failure(code: -1, message: "飞书没有返回你的主日历", retryable: false) }
        return id
    }

    /// `GET …/events/instance_view`: every meeting in the range, repeating ones spread out.
    public static func instancesRequest(calendarID: String, range: Range, token: String) -> URLRequest {
        let id = calendarID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? calendarID
        return FeishuAPI.request("GET", "open-apis/calendar/v4/calendars/\(id)/events/instance_view",
                                 query: ["start_time": String(Int(range.start.timeIntervalSince1970)),
                                         "end_time": String(Int(range.end.timeIntervalSince1970))],
                                 token: token)
    }

    /// The meetings in start order. Cancelled ones and those the person declined are left out.
    public static func parseMeetings(_ data: Data, status: Int) throws -> [Meeting] {
        let items = try FeishuAPI.parseReply(data, status: status)["items"] as? [[String: Any]] ?? []
        return items.compactMap(meeting).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    private static func meeting(_ item: [String: Any]) -> Meeting? {
        guard (item["status"] as? String) != "cancelled" else { return nil }
        let response: Meeting.Response
        switch item["self_rsvp_status"] as? String {
        case "decline", "removed": return nil
        case "tentative": response = .tentative
        case "needs_action": response = .pending
        default: response = .accepted
        }
        guard let start = time(item["start_time"]), let end = time(item["end_time"]) else { return nil }
        let title = (item["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Meeting(id: item["event_id"] as? String ?? "", title: title.isEmpty ? "（无主题）" : title,
                       start: start.date, end: end.date, allDay: start.allDay,
                       location: (item["location"] as? [String: Any])?["name"] as? String ?? "",
                       organizer: (item["event_organizer"] as? [String: Any])?["display_name"] as? String ?? "",
                       meetingURL: (item["vchat"] as? [String: Any])?["meeting_url"] as? String ?? "",
                       appLink: item["app_link"] as? String ?? "", response: response)
    }

    /// A timestamp in seconds as a string, or an all-day `date`, which is read in the
    /// Mac's own zone: Feishu keeps all-day events in UTC, but they mean the local day.
    private static func time(_ value: Any?) -> (date: Date, allDay: Bool)? {
        guard let object = value as? [String: Any] else { return nil }
        if let stamp = (object["timestamp"] as? String).flatMap(TimeInterval.init) ?? object["timestamp"] as? TimeInterval {
            return (Date(timeIntervalSince1970: stamp), false)
        }
        guard let day = object["date"] as? String, let date = ChatHistory.date(day, timeZone: .current) else { return nil }
        return (date, true)
    }

    // MARK: For the model

    /// The model's `{"start_time": …, "end_time": …}`. The end defaults to the end of the
    /// start's day; a range longer than `maxDays` is cut. A failure's message goes back to it.
    public static func range(arguments: String, calendar: Calendar = .current) throws -> Range {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] else {
            throw ChatFailure("参数不是 JSON 对象")
        }
        let zone = calendar.timeZone
        guard let startText = object["start_time"] as? String, let start = ChatHistory.date(startText, timeZone: zone) else {
            throw ChatFailure("start_time 缺少或看不懂，要 ISO 8601 格式，例如 2026-12-11T00:00:00+08:00")
        }
        var end = Range.day(of: start, calendar: calendar).end
        if let endText = object["end_time"] as? String, !endText.isEmpty {
            guard let parsed = ChatHistory.date(endText, timeZone: zone) else { throw ChatFailure("end_time 看不懂，格式同 start_time") }
            end = parsed
        }
        guard start < end else { throw ChatFailure("start_time 要早于 end_time") }
        let longest = calendar.date(byAdding: .day, value: maxDays, to: start)!
        return Range(start: start, end: min(end, longest))
    }

    /// What the model reads: the range, then one line per meeting.
    public static func text(_ meetings: [Meeting], range: Range, now: Date = Date(), calendar: Calendar = .current) -> String {
        let span = "\(dayText(range.start, calendar: calendar)) 到 \(dayText(range.end.addingTimeInterval(-1), calendar: calendar))"
        guard !meetings.isEmpty else { return "提问人的日历 \(span) 没有会议和日程。" }
        let clashing = conflicts(meetings)
        let lines = meetings.map { meeting in
            var parts = ["\(dayText(meeting.start, calendar: calendar)) \(timeText(meeting, calendar: calendar))", meeting.title]
            if !meeting.location.isEmpty { parts.append("地点：\(meeting.location)") }
            if !meeting.organizer.isEmpty { parts.append("组织者：\(meeting.organizer)") }
            if !meeting.meetingURL.isEmpty { parts.append("有视频会议") }
            if let response = responseText(meeting.response) { parts.append(response) }
            if clashing.contains(meeting.id) { parts.append("和别的会时间重叠") }
            if !meeting.allDay, meeting.end <= now { parts.append("已结束") }
            return "- " + parts.joined(separator: "；")
        }
        return "提问人的日历 \(span)，共 \(meetings.count) 个：\n" + lines.joined(separator: "\n")
    }

    /// The ids of timed meetings that overlap another one.
    public static func conflicts(_ meetings: [Meeting]) -> Set<String> {
        let timed = meetings.filter { !$0.allDay }.sorted { $0.start < $1.start }
        var found: Set<String> = []
        for (index, meeting) in timed.enumerated() {
            for later in timed[(index + 1)...] {
                guard later.start < meeting.end else { break }
                found.formUnion([meeting.id, later.id])
            }
        }
        return found
    }

    // MARK: Cards

    /// The lines a card lists the meetings with: time, linked title, room, join link and
    /// marks. Titles are the person's own: the card goes only to them.
    public static func cardLines(_ meetings: [Meeting], now: Date = Date(), calendar: Calendar = .current) -> String {
        let clashing = conflicts(meetings)
        return meetings.map { meeting in
            let title = RemoteReport.escape(meeting.title)
            var parts = ["**\(timeText(meeting, calendar: calendar))**",
                         meeting.appLink.isEmpty ? title : "[\(title)](\(meeting.appLink))"]
            if !meeting.location.isEmpty { parts.append(RemoteReport.escape(meeting.location)) }
            if !meeting.meetingURL.isEmpty { parts.append("[入会](\(meeting.meetingURL))") }
            if let response = responseText(meeting.response) { parts.append(response) }
            if clashing.contains(meeting.id) { parts.append("⚠️ 时间重叠") }
            if !meeting.allDay, meeting.end <= now { parts.append("已结束") }
            return parts.joined(separator: " · ")
        }.joined(separator: "\n")
    }

    /// A day's meetings, as the answer to 「今天的会」.
    public static func dayCard(_ meetings: [Meeting], day: Date, now: Date = Date(), calendar: Calendar = .current) -> FeishuCard {
        let title = "\(calendar.isDate(day, inSameDayAs: now) ? "今天" : dayText(day, calendar: calendar))的会"
        guard !meetings.isEmpty else { return FeishuCard(title: title, tone: .grey, blocks: ["日历上没有会议和日程。"]) }
        return FeishuCard(title: "\(title)（\(meetings.count) 个）", tone: .blue,
                          blocks: [cardLines(meetings, now: now, calendar: calendar)],
                          note: "只看得到你自己日历上的，已拒绝的不列出")
    }

    public static func failedCard(_ reason: String) -> FeishuCard {
        FeishuCard(title: "没查到日程", tone: .grey, blocks: [reason])
    }

    /// `10:00–11:00`, or 全天.
    static func timeText(_ meeting: Meeting, calendar: Calendar) -> String {
        guard !meeting.allDay else { return "全天" }
        return "\(clock(meeting.start, calendar: calendar))–\(clock(meeting.end, calendar: calendar))"
    }

    private static func responseText(_ response: Meeting.Response) -> String? {
        switch response {
        case .accepted: nil
        case .tentative: "待定"
        case .pending: "还没回复邀请"
        }
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `12月11日 周四`.
    static func dayText(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M月d日 EEE"
        return formatter.string(from: date)
    }
}
