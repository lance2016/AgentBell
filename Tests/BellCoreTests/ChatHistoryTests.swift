import Foundation
import Testing
@testable import BellCore

struct ChatHistoryTests {
    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    /// 2026-12-09 15:04 in Shanghai.
    let now = ISO8601DateFormatter().date(from: "2026-12-09T07:04:00Z")!

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    @Test func readsTheRangeTheModelAskedFor() throws {
        let query = try ChatHistory.query(arguments: #"{"start_time":"2026-12-09T00:00:00+08:00","end_time":"2026-12-09T12:00:00+08:00","limit":50}"#,
                                          now: now, timeZone: shanghai)
        #expect(query == ChatHistory.Query(start: date("2026-12-08T16:00:00Z"), end: date("2026-12-09T04:00:00Z"), limit: 50))
    }

    @Test func fillsInTheEndAndTheLimit() throws {
        let query = try ChatHistory.query(arguments: #"{"start_time":"2026-12-09"}"#, now: now, timeZone: shanghai)
        #expect(query == ChatHistory.Query(start: date("2026-12-08T16:00:00Z"), end: now, limit: ChatHistory.defaultLimit))
    }

    @Test(arguments: [
        ("2026-12-09 08:30", "2026-12-09T00:30:00Z"),
        ("2026-12-09T08:30:00", "2026-12-09T00:30:00Z"),
        ("2026-12-09T08:30:00.500+08:00", "2026-12-09T00:30:00Z"),
        ("2026-12-09T00:30:00Z", "2026-12-09T00:30:00Z"),
    ])
    func readsCommonTimeFormats(_ text: String, _ expected: String) throws {
        let parsed = try #require(ChatHistory.date(text, timeZone: shanghai))
        #expect(abs(parsed.timeIntervalSince(date(expected))) < 1)
    }

    @Test func keepsTheLimitAndTheEndWithinBounds() throws {
        let query = try ChatHistory.query(arguments: #"{"start_time":"2026-12-09","end_time":"2026-12-31","limit":5000}"#,
                                          now: now, timeZone: shanghai)
        #expect(query.limit == ChatHistory.maxLimit)
        #expect(query.end == now)
    }

    @Test(arguments: [
        "not json",
        #"{}"#,
        #"{"start_time":"昨天"}"#,
        #"{"start_time":"2026-12-10"}"#,
        #"{"start_time":"2026-12-09","end_time":"2026-12-08"}"#,
    ])
    func refusesWhatItCannotRead(_ arguments: String) {
        #expect(throws: ChatFailure.self) { try ChatHistory.query(arguments: arguments, now: now, timeZone: shanghai) }
    }

    @Test func transcriptNamesPeopleInTimeOrder() {
        let query = ChatHistory.Query(start: date("2026-12-08T16:00:00Z"), end: now, limit: 2)
        let entries = [
            ChatHistory.Entry(id: "om_2", senderID: "cli_bot", fromApp: true, text: "好的", at: date("2026-12-09T02:05:00Z")),
            ChatHistory.Entry(id: "om_1", senderID: "ou_zhangsan", fromApp: false, text: "接口改了\n记得更新", at: date("2026-12-09T02:03:00Z")),
            ChatHistory.Entry(id: "om_3", senderID: "ou_unknown1234", fromApp: false, text: "[图片]", at: date("2026-12-09T02:06:00Z")),
        ]
        let text = ChatHistory.transcript(entries, query: query, truncated: true,
                                          names: ["ou_zhangsan": "张三", "cli_bot": "小助手"], timeZone: shanghai)
        #expect(text == """
            这个聊天 12-09 00:00 到 12-09 15:04 的消息，共 3 条（超过上限，只有最近的 3 条），按时间顺序：
            [12-09 10:03] 张三：接口改了
              记得更新
            [12-09 10:05] 小助手：好的
            [12-09 10:06] 成员…1234：[图片]
            """)
    }

    @Test func saysWhenThereIsNothing() {
        let query = ChatHistory.Query(start: date("2026-12-08T16:00:00Z"), end: now, limit: 10)
        #expect(ChatHistory.transcript([], query: query, truncated: false, names: [:], timeZone: shanghai)
            == "这个聊天 12-09 00:00 到 12-09 15:04 没有消息。")
    }

    @Test func asksForTheChatNewestFirst() throws {
        let request = FeishuAPI.messagesRequest(chatID: "oc_group", start: date("2026-12-08T16:00:00Z"), end: now,
                                                pageToken: "next", token: "t")
        let items = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(request.url?.path == "/open-apis/im/v1/messages")
        #expect(query == ["container_id_type": "chat", "container_id": "oc_group", "start_time": "1796745600",
                          "end_time": "1796799840", "sort_type": "ByCreateTimeDesc", "page_size": "50", "page_token": "next"])
    }

    @Test func readsAPageOfMessages() throws {
        let data = Data(#"""
            {"code":0,"msg":"success","data":{"has_more":true,"page_token":"p2","items":[
            {"message_id":"om_1","msg_type":"text","create_time":"1796781780000","sender":{"id":"ou_zhangsan","id_type":"open_id","sender_type":"user"},
             "body":{"content":"{\"text\":\"@_user_1 看下这个\"}"},"mentions":[{"key":"@_user_1","id":"ou_lisi","id_type":"open_id","name":"李四"}]},
            {"message_id":"om_2","msg_type":"image","create_time":"1796781790000","sender":{"id":"ou_lisi","sender_type":"user"},"body":{"content":"{\"image_key\":\"img_1\"}"}},
            {"message_id":"om_3","msg_type":"interactive","create_time":"1796781800000","sender":{"id":"cli_bot","id_type":"app_id","sender_type":"app"},
             "body":{"content":"{\"title\":\"\",\"elements\":[[{\"tag\":\"text\",\"text\":\"好的，已经记下\"}]]}"}},
            {"message_id":"om_4","msg_type":"text","deleted":true,"create_time":"1796781810000","sender":{"id":"ou_lisi"},"body":{"content":"{\"text\":\"撤回了\"}"}},
            {"message_id":"om_5","msg_type":"system","create_time":"1796781820000","sender":{"id":""},"body":{"content":"{}"}}
            ]}}
            """#.utf8)
        let (entries, next) = try FeishuAPI.parseMessages(data, status: 200)
        #expect(next == "p2")
        #expect(entries == [
            ChatHistory.Entry(id: "om_1", senderID: "ou_zhangsan", fromApp: false, text: "@李四 看下这个", at: date("2026-12-09T02:03:00Z")),
            ChatHistory.Entry(id: "om_2", senderID: "ou_lisi", fromApp: false, text: "[图片]", at: date("2026-12-09T02:03:10Z")),
            ChatHistory.Entry(id: "om_3", senderID: "cli_bot", fromApp: true, text: "[卡片] 好的，已经记下", at: date("2026-12-09T02:03:20Z")),
        ])
    }

    @Test func theLastPageHasNoNext() throws {
        let data = Data(#"{"code":0,"data":{"has_more":false,"page_token":"","items":[]}}"#.utf8)
        #expect(try FeishuAPI.parseMessages(data, status: 200).next == nil)
    }

    @Test func aMissingPermissionIsAFailure() {
        let data = Data(#"{"code":99991672,"msg":"Access denied"}"#.utf8)
        #expect(throws: FeishuAPI.Failure.self) { try FeishuAPI.parseMessages(data, status: 400) }
    }

    @Test func readsMemberNames() throws {
        let request = FeishuAPI.membersRequest(chatID: "oc_group", pageToken: nil, token: "t")
        #expect(request.url?.path == "/open-apis/im/v1/chats/oc_group/members")
        let data = Data(#"""
            {"code":0,"data":{"has_more":false,"items":[{"member_id":"ou_zhangsan","name":"张三"},{"member_id":"ou_x","name":""}]}}
            """#.utf8)
        let (names, next) = try FeishuAPI.parseMembers(data, status: 200)
        #expect(names == ["ou_zhangsan": "张三"])
        #expect(next == nil)
    }
}
