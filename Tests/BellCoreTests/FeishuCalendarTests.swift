import Foundation
import Testing
@testable import BellCore

struct FeishuCalendarTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    /// 2026-12-11 09:00 in Shanghai.
    private let morning = Date(timeIntervalSince1970: 1_796_950_800)

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: morning)!
    }

    private func meeting(_ id: String, _ start: Int, _ end: Int, title: String = "周会") -> FeishuCalendar.Meeting {
        .init(id: id, title: title, start: at(start), end: at(end))
    }

    @Test func requestsThePrimaryCalendarThenItsInstances() throws {
        let primary = FeishuCalendar.primaryRequest(token: "ut")
        #expect(primary.httpMethod == "POST")
        #expect(primary.url?.path == "/open-apis/calendar/v4/calendars/primary")
        #expect(primary.value(forHTTPHeaderField: "Authorization") == "Bearer ut")
        let reply = Data(#"{"code":0,"data":{"calendars":[{"calendar":{"calendar_id":"feishu.cn_abc@group.calendar.feishu.cn","type":"primary"}}]}}"#.utf8)
        let id = try FeishuCalendar.parsePrimaryID(reply, status: 200)
        #expect(id == "feishu.cn_abc@group.calendar.feishu.cn")
        #expect(throws: FeishuAPI.Failure.self) {
            try FeishuCalendar.parsePrimaryID(Data(#"{"code":0,"data":{"calendars":[]}}"#.utf8), status: 200)
        }

        let range = FeishuCalendar.Range.day(of: morning, calendar: calendar)
        let request = FeishuCalendar.instancesRequest(calendarID: id, range: range, token: "ut")
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString.hasPrefix(
            "https://open.feishu.cn/open-apis/calendar/v4/calendars/feishu.cn_abc@group.calendar.feishu.cn/events/instance_view?") == true)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "start_time" }?.value == String(Int(range.start.timeIntervalSince1970)))
        #expect(Int(query.first { $0.name == "end_time" }?.value ?? "") == Int(range.start.timeIntervalSince1970) + 86_400)
    }

    @Test func parsesMeetingsInOrderWithoutCancelledOrDeclined() throws {
        let ten = Int(at(10).timeIntervalSince1970), eleven = Int(at(11).timeIntervalSince1970), nine = Int(at(9).timeIntervalSince1970)
        let reply = Data("""
        {"code":0,"data":{"items":[
          {"event_id":"b","summary":"评审会","start_time":{"timestamp":"\(ten)"},"end_time":{"timestamp":"\(eleven)"},
           "location":{"name":"3F 大会议室"},"event_organizer":{"display_name":"张三"},
           "vchat":{"vc_type":"vc","meeting_url":"https://vc.example.test/j/1"},"app_link":"https://applink.example.test/e/b",
           "self_rsvp_status":"needs_action","status":"confirmed"},
          {"event_id":"a","summary":" ","start_time":{"timestamp":"\(nine)"},"end_time":{"timestamp":"\(ten)"},"self_rsvp_status":"accept"},
          {"event_id":"c","summary":"取消了","start_time":{"timestamp":"\(nine)"},"end_time":{"timestamp":"\(ten)"},"status":"cancelled"},
          {"event_id":"d","summary":"拒绝了","start_time":{"timestamp":"\(nine)"},"end_time":{"timestamp":"\(ten)"},"self_rsvp_status":"decline"},
          {"event_id":"e","summary":"年假","start_time":{"date":"2026-12-11"},"end_time":{"date":"2026-12-11"},"self_rsvp_status":"tentative"}
        ]}}
        """.utf8)
        let meetings = try FeishuCalendar.parseMeetings(reply, status: 200)
        // The all-day one starts at midnight of the Mac's own zone.
        #expect(meetings.map(\.id).filter { $0 != "e" } == ["a", "b"])
        #expect(Set(meetings.map(\.id)) == ["a", "b", "e"])
        let review = try #require(meetings.first { $0.id == "b" })
        #expect(review == .init(id: "b", title: "评审会", start: at(10), end: at(11), location: "3F 大会议室", organizer: "张三",
                                meetingURL: "https://vc.example.test/j/1", appLink: "https://applink.example.test/e/b", response: .pending))
        #expect(meetings.first { $0.id == "a" }?.title == "（无主题）")
        #expect(meetings.first { $0.id == "e" }?.allDay == true)
        #expect(meetings.first { $0.id == "e" }?.response == .tentative)
        #expect(throws: FeishuAPI.Failure.self) {
            try FeishuCalendar.parseMeetings(Data(#"{"code":99991679,"msg":"no scope"}"#.utf8), status: 400)
        }
    }

    @Test func theModelsRangeDefaultsToTheDayAndIsCut() throws {
        let day = try FeishuCalendar.range(arguments: #"{"start_time":"2026-12-11T00:00:00+08:00"}"#, calendar: calendar)
        #expect(day == FeishuCalendar.Range.day(of: morning, calendar: calendar))
        let local = try FeishuCalendar.range(arguments: #"{"start_time":"2026-12-11 14:00","end_time":"2026-12-11 18:00"}"#,
                                             calendar: calendar)
        #expect(local == .init(start: at(14), end: at(18)))
        let long = try FeishuCalendar.range(arguments: #"{"start_time":"2026-12-01","end_time":"2027-03-01"}"#, calendar: calendar)
        #expect(long.end.timeIntervalSince(long.start) == TimeInterval(FeishuCalendar.maxDays * 86_400))
        #expect(throws: ChatFailure.self) { try FeishuCalendar.range(arguments: "{}", calendar: calendar) }
        #expect(throws: ChatFailure.self) {
            try FeishuCalendar.range(arguments: #"{"start_time":"2026-12-11T10:00:00+08:00","end_time":"2026-12-11T09:00:00+08:00"}"#,
                                     calendar: calendar)
        }
    }

    @Test func overlappingMeetingsAreMarked() {
        let meetings = [meeting("a", 9, 10), meeting("b", 10, 11), meeting("c", 10, 12), meeting("d", 14, 15),
                        .init(id: "e", title: "年假", start: at(0), end: at(0), allDay: true)]
        #expect(FeishuCalendar.conflicts(meetings) == ["b", "c"])
    }

    @Test func theModelReadsOneLinePerMeeting() {
        let range = FeishuCalendar.Range.day(of: morning, calendar: calendar)
        #expect(FeishuCalendar.text([], range: range, now: morning, calendar: calendar) == "提问人的日历 12月11日 周五 到 12月11日 周五 没有会议和日程。")
        let text = FeishuCalendar.text([
            .init(id: "a", title: "站会", start: at(8, 30), end: at(8, 45)),
            .init(id: "b", title: "评审会", start: at(10), end: at(11), location: "3F", organizer: "张三",
                  meetingURL: "https://vc.example.test", response: .pending),
        ], range: range, now: morning, calendar: calendar)
        #expect(text == """
        提问人的日历 12月11日 周五 到 12月11日 周五，共 2 个：
        - 12月11日 周五 08:30–08:45；站会；已结束
        - 12月11日 周五 10:00–11:00；评审会；地点：3F；组织者：张三；有视频会议；还没回复邀请
        """)
    }

    @Test func theDayCardLinksTitlesAndJoinLinks() {
        let card = FeishuCalendar.dayCard([
            .init(id: "a", title: "评审*会", start: at(10), end: at(11), location: "3F", meetingURL: "https://vc.example.test",
                  appLink: "https://applink.example.test"),
        ], day: morning, now: morning, calendar: calendar)
        #expect(card.title == "今天的会（1 个）")
        #expect(card.blocks == ["**10:00–11:00** · [评审\\*会](https://applink.example.test) · 3F · [入会](https://vc.example.test)"])
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: morning)!
        let empty = FeishuCalendar.dayCard([], day: tomorrow, now: morning, calendar: calendar)
        #expect(empty.title == "12月12日 周六的会")
        #expect(empty.blocks == ["日历上没有会议和日程。"])
    }

    @Test func meetingWordsAreCommandsOnlyAsTheWholeMessage() {
        #expect(RemoteCommand.parse("今天的会") == .meetings(0))
        #expect(RemoteCommand.parse("我今天有哪些会？") == .meetings(0))
        #expect(RemoteCommand.parse("明天有什么会") == .meetings(1))
        #expect(RemoteCommand.parse("今天的会开得怎么样") == .none)
        #expect(RemoteCommand.parse("早报") == .brief)
        #expect(RemoteCommand.parse("早报写了吗") == .none)
        #expect(RemoteCommand.meetings(0).capability == .calendar)
        #expect(RemoteCommand.brief.capability == nil)
        #expect(MenuCommand.meetings.capability == .calendar)
        #expect(MenuCommand.brief.capability == .sessions)
    }

    @Test func theCalendarToolSitsBehindItsOwnPermission() throws {
        #expect(RemoteChatTool.readCalendar.capability == .calendar)
        #expect(RemoteCapability.grantable.contains(.calendar))
        let prompts = ChatPrompts(name: "LUMO")
        let spec = RemoteChatTool.readCalendar.spec(prompts)
        #expect(spec.name == "read_my_calendar")
        #expect(ChatPrompt.isJSONObject(spec.parameters))
        #expect(ChatPrompt.readCalendarParameters.isJSON)
    }
}
