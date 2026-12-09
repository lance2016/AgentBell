import Foundation
import Testing
@testable import BellCore

struct FeishuFrameTests {
    @Test func pingMatchesTheSDKBytes() {
        // Go SDK: NewPingFrame(7).Marshal(). Required fields are written even when zero.
        let expected: [UInt8] = [0x08, 0x00, 0x10, 0x00, 0x18, 0x07, 0x20, 0x00,
                                 0x2A, 0x0C, 0x0A, 0x04] + Array("type".utf8) + [0x12, 0x04] + Array("ping".utf8)
        #expect(Array(FeishuFrame.ping(service: 7).encoded()) == expected)
    }

    @Test func roundTripsEveryField() throws {
        var frame = FeishuFrame(seqID: 300, logID: 1 << 40, service: 12, method: 1,
                                headers: [.init("type", "event"), .init("message_id", "m1"), .init("sum", "1")],
                                payload: Data(#"{"a":1}"#.utf8))
        frame.payloadEncoding = "json"
        frame.payloadType = "event"
        frame.logIDNew = "log-new"
        let decoded = try FeishuFrame(decoding: frame.encoded())
        #expect(decoded == frame)
        #expect(decoded.header("type") == "event")
        #expect(decoded.intHeader("sum") == 1)
    }

    @Test func skipsUnknownFields() throws {
        var data = FeishuFrame(service: 3, method: 0).encoded()
        // field 20 varint, field 21 fixed64, field 22 fixed32
        data.append(contentsOf: [0xA0, 0x01, 0x05, 0xA9, 0x01, 1, 2, 3, 4, 5, 6, 7, 8, 0xB5, 0x01, 1, 2, 3, 4])
        let decoded = try FeishuFrame(decoding: data)
        #expect(decoded.service == 3)
    }

    @Test func rejectsTruncatedData() {
        let data = FeishuFrame.ping(service: 1).encoded().dropLast(3)
        #expect(throws: FeishuFrame.DecodeError.self) { try FeishuFrame(decoding: Data(data)) }
    }

    @Test func acknowledgementKeepsTheFrameAndAddsTiming() throws {
        let frame = FeishuFrame(seqID: 9, logID: 4, service: 2, method: 1,
                                headers: [.init("type", "event"), .init("message_id", "m")], payload: Data("{}".utf8))
        let ack = frame.acknowledgement(handledIn: 12)
        #expect(ack.seqID == 9 && ack.logID == 4 && ack.service == 2 && ack.method == 1)
        #expect(ack.header("biz_rt") == "12")
        #expect(ack.header("message_id") == "m")
        let body = try JSONSerialization.jsonObject(with: ack.payload!) as? [String: Any]
        #expect(body?["code"] as? Int == 200)
    }

    @Test func joinsSplitPayloads() {
        var fragments = FeishuFragments()
        let start = Date()
        #expect(fragments.add(messageID: "m", sum: 1, seq: 0, payload: Data("whole".utf8), at: start) == Data("whole".utf8))
        #expect(fragments.add(messageID: "m2", sum: 3, seq: 2, payload: Data("c".utf8), at: start) == nil)
        #expect(fragments.add(messageID: "m2", sum: 3, seq: 0, payload: Data("a".utf8), at: start) == nil)
        #expect(fragments.add(messageID: "m2", sum: 3, seq: 1, payload: Data("b".utf8), at: start) == Data("abc".utf8))
        // A part out of range is dropped; an old incomplete message expires.
        #expect(fragments.add(messageID: "m3", sum: 2, seq: 5, payload: Data("x".utf8), at: start) == nil)
        #expect(fragments.add(messageID: "m4", sum: 2, seq: 0, payload: Data("x".utf8), at: start) == nil)
        #expect(fragments.add(messageID: "m4", sum: 2, seq: 1, payload: Data("y".utf8), at: start.addingTimeInterval(10)) == nil)
    }
}

struct FeishuEventTests {
    static let appID = "cli_test"
    static let bot = "ou_bot"

    static func envelope(chatType: String = "group", messageType: String = "text", content: String,
                         mentions: String = "[]", senderType: String = "user", appID: String = appID,
                         eventType: String = "im.message.receive_v1") -> Data {
        let escaped = content.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return Data("""
        {"schema":"2.0","header":{"event_id":"ev1","event_type":"\(eventType)","create_time":"1765000000000",
         "token":"","app_id":"\(appID)","tenant_key":"t"},
         "event":{"sender":{"sender_id":{"open_id":"ou_zhangsan","union_id":"on_1","user_id":"u1"},
                            "sender_type":"\(senderType)","tenant_key":"t"},
                  "message":{"message_id":"om_1","root_id":"","parent_id":"","create_time":"1765000000000",
                             "chat_id":"oc_group","chat_type":"\(chatType)","message_type":"\(messageType)",
                             "content":"\(escaped)","mentions":\(mentions)}}}
        """.utf8)
    }

    static let botMention = #"[{"key":"@_user_1","id":{"open_id":"ou_bot"},"name":"AgentBell"}]"#

    @Test func readsAGroupTextMentioningTheBot() throws {
        let data = Self.envelope(content: #"{"text":"@_user_1 hello"}"#, mentions: Self.botMention)
        guard case .message(let message, let eventID) = try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) else {
            Issue.record("not a message")
            return
        }
        #expect(eventID == "ev1")
        #expect(message.messageID == "om_1")
        #expect(message.chatID == "oc_group")
        #expect(message.chatKind == .group)
        #expect(message.senderID == "ou_zhangsan")
        #expect(message.type == "text")
        #expect(message.text == "hello")
        #expect(message.mentionsBot)
        #expect(message.sentAt == Date(timeIntervalSince1970: 1_765_000_000))
    }

    @Test func aGroupMessageMentioningSomeoneElseDoesNotCount() throws {
        let mentions = #"[{"key":"@_user_1","id":{"open_id":"ou_lisi"},"name":"李四"}]"#
        let data = Self.envelope(content: #"{"text":"@_user_1 看看"}"#, mentions: mentions)
        guard case .message(let message, _) = try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) else {
            Issue.record("not a message")
            return
        }
        #expect(!message.mentionsBot)
        #expect(message.text == "@李四 看看")
    }

    @Test func aDirectMessageAlwaysCountsAsMentioned() throws {
        let data = Self.envelope(chatType: "p2p", content: #"{"text":"hello"}"#)
        guard case .message(let message, _) = try FeishuEvent.parse(data, appID: Self.appID, botOpenID: nil) else {
            Issue.record("not a message")
            return
        }
        #expect(message.chatKind == .direct)
        #expect(message.mentionsBot)
    }

    @Test func readsPostMessages() throws {
        let post = #"{"title":"标题","content":[[{"tag":"at","user_id":"@_user_1"},{"tag":"text","text":" 第一行 "},{"tag":"a","text":"链接","href":"https://example.com"}],[{"tag":"img","image_key":"k"},{"tag":"text","text":"第二行"}]]}"#
        let data = Self.envelope(messageType: "post", content: post, mentions: Self.botMention)
        guard case .message(let message, _) = try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) else {
            Issue.record("not a message")
            return
        }
        // A link titled with other words keeps its address: an MR link may be written that way.
        #expect(message.text == "标题\n第一行 链接 https://example.com\n第二行")
        #expect(message.mentionsBot)
    }

    @Test func readsPostMessagesWrappedInALanguage() throws {
        let post = #"{"zh_cn":{"title":"","content":[[{"tag":"text","text":"你好"}]]}}"#
        let data = Self.envelope(chatType: "p2p", messageType: "post", content: post)
        guard case .message(let message, _) = try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) else {
            Issue.record("not a message")
            return
        }
        #expect(message.text == "你好")
    }

    @Test func imagesCarryNoText() throws {
        let data = Self.envelope(chatType: "p2p", messageType: "image", content: #"{"image_key":"img_1"}"#)
        guard case .message(let message, _) = try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) else {
            Issue.record("not a message")
            return
        }
        #expect(message.text == nil)
    }

    @Test func messagesFromAppsAreSetApart() throws {
        let data = Self.envelope(content: #"{"text":"hi"}"#, senderType: "app")
        #expect(try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) == .fromApp(messageID: "om_1"))
    }

    @Test func eventsForAnotherAppAreRefused() throws {
        let data = Self.envelope(content: #"{"text":"hi"}"#, appID: "cli_other")
        #expect(try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot) == .foreignApp("cli_other"))
    }

    @Test func otherEventTypesPassThrough() throws {
        let data = Self.envelope(content: "{}", eventType: "im.chat.member.bot.added_v1")
        #expect(try FeishuEvent.parse(data, appID: Self.appID, botOpenID: Self.bot)
            == .other(type: "im.chat.member.bot.added_v1", eventID: "ev1"))
    }

    @Test func garbageIsAnError() {
        #expect(throws: FeishuEvent.ParseError.self) {
            try FeishuEvent.parse(Data("nope".utf8), appID: Self.appID, botOpenID: nil)
        }
    }
}

struct RemoteGateTests {
    static func message(_ id: String = "om_1", kind: RemoteMessage.ChatKind = .direct, sender: String = "ou_a",
                        text: String? = "hi", mentioned: Bool = true) -> RemoteMessage {
        RemoteMessage(messageID: id, chatID: "oc_1", chatKind: kind, senderID: sender, type: "text",
                      text: text, mentionsBot: mentioned, sentAt: Date())
    }

    @Test func acceptsAnAllowedSenderOnce() {
        var gate = RemoteGate(allowed: ["ou_a"])
        #expect(gate.check(Self.message(), eventID: "ev1") == .accept)
        #expect(gate.check(Self.message(), eventID: "ev2") == .duplicate)
        #expect(gate.check(Self.message("om_2"), eventID: "ev1") == .duplicate)
    }

    @Test func refusesStrangersAndRemembersThem() {
        var gate = RemoteGate(allowed: ["ou_a"])
        #expect(gate.check(Self.message(sender: "ou_b")) == .notAllowed)
        #expect(gate.check(Self.message(sender: "ou_b")) == .duplicate)
        #expect(RemoteGate(allowed: []).allowed.isEmpty)
        var empty = RemoteGate(allowed: [])
        #expect(empty.check(Self.message()) == .notAllowed)
    }

    @Test func groupMessagesMustMentionTheBot() {
        var gate = RemoteGate(allowed: ["ou_a"])
        #expect(gate.check(Self.message("1", kind: .group, mentioned: false)) == .notMentioned)
        #expect(gate.check(Self.message("2", kind: .group, mentioned: true)) == .accept)
    }

    @Test func messagesWithoutTextAreUnsupported() {
        var gate = RemoteGate(allowed: ["ou_a"])
        #expect(gate.check(Self.message("1", text: nil)) == .unsupported)
        #expect(gate.check(Self.message("2", text: "")) == .unsupported)
    }

    @Test func limitsHowOftenOneSenderIsHeard() {
        var gate = RemoteGate(allowed: ["ou_a", "ou_b"], rateLimit: 2, ratePeriod: 60)
        let start = Date()
        #expect(gate.check(Self.message("1"), at: start) == .accept)
        #expect(gate.check(Self.message("2"), at: start) == .accept)
        #expect(gate.check(Self.message("3"), at: start) == .rateLimited)
        #expect(gate.check(Self.message("4", sender: "ou_b"), at: start) == .accept)
        #expect(gate.check(Self.message("5"), at: start.addingTimeInterval(61)) == .accept)
    }

    @Test func oldMessagesAreNotActedOn() {
        var gate = RemoteGate(allowed: ["ou_a"], maxAge: 120)
        let old = RemoteMessage(messageID: "1", chatID: "oc", chatKind: .direct, senderID: "ou_a", type: "text",
                                text: "hi", mentionsBot: true, sentAt: Date().addingTimeInterval(-240))
        #expect(gate.check(old) == .stale)
        #expect(gate.check(Self.message("2")) == .accept)
    }

    @Test func forgetsTheOldestIdsPastItsMemory() {
        var gate = RemoteGate(allowed: ["ou_a"], rateLimit: 100, memory: 2)
        _ = gate.check(Self.message("1"))
        _ = gate.check(Self.message("2"))
        _ = gate.check(Self.message("3"))
        #expect(gate.check(Self.message("1")) == .accept)
        #expect(gate.check(Self.message("3")) == .duplicate)
    }

    @Test func parsesTheAllowlistField() {
        #expect(RemoteGate.parseAllowlist("ou_a, ou_b，ou_c\nou_a  ") == ["ou_a", "ou_b", "ou_c"])
        #expect(RemoteGate.parseAllowlist("  ").isEmpty)
    }
}

struct FeishuAPITests {
    @Test func readsTheEndpoint() throws {
        let body = #"{"code":0,"msg":"ok","data":{"URL":"wss://msg-frontier.feishu.cn/ws/v2?device_id=1&service_id=33&access_key=k","ClientConfig":{"ReconnectCount":-1,"ReconnectInterval":120,"ReconnectNonce":30,"PingInterval":120}}}"#
        let endpoint = try FeishuAPI.parseEndpoint(Data(body.utf8), status: 200)
        #expect(endpoint.url.host == "msg-frontier.feishu.cn")
        #expect(endpoint.serviceID == 33)
        #expect(endpoint.config == .init(reconnectCount: -1, reconnectInterval: 120, reconnectNonce: 30, pingInterval: 120))
    }

    @Test func wrongCredentialsAreNotRetried() {
        let body = #"{"code":10014,"msg":"app secret invalid"}"#
        #expect(throws: FeishuAPI.Failure(code: 10014, message: "app secret invalid", retryable: false)) {
            try FeishuAPI.parseEndpoint(Data(body.utf8), status: 200)
        }
        #expect(FeishuAPI.Failure(code: 10014, message: "", retryable: false).errorDescription == "App ID 或 App Secret 不对（10014）")
    }

    @Test func serverTroubleIsRetried() {
        #expect(throws: FeishuAPI.Failure(code: 1, message: "busy", retryable: true)) {
            try FeishuAPI.parseEndpoint(Data(#"{"code":1,"msg":"busy"}"#.utf8), status: 200)
        }
        #expect(throws: FeishuAPI.Failure(code: 502, message: "HTTP 502", retryable: true)) {
            try FeishuAPI.parseEndpoint(Data("<html>".utf8), status: 502)
        }
    }

    @Test func endpointRequestCarriesTheCredentials() throws {
        let request = FeishuAPI.endpointRequest(appID: "cli_x", appSecret: "s3cret")
        #expect(request.url?.absoluteString == "https://open.feishu.cn/callback/ws/endpoint")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
        #expect(body == ["AppID": "cli_x", "AppSecret": "s3cret"])
    }

    @Test func readsHandshakeRefusals() {
        let limit = FeishuAPI.handshakeFailure(status: 400, headers: ["Handshake-Status": "514", "Handshake-Msg": "limit",
                                                                       "Handshake-Autherrcode": "1000040350"])
        #expect(limit.code == 1_000_040_350 && !limit.retryable)
        #expect(!FeishuAPI.handshakeFailure(status: 403, headers: [:]).retryable)
        #expect(FeishuAPI.handshakeFailure(status: 500, headers: [:]).retryable)
    }

    @Test func readsTheTenantToken() throws {
        let now = Date()
        let token = try FeishuAPI.parseTenantToken(Data(#"{"code":0,"msg":"ok","tenant_access_token":"t-1","expire":7200}"#.utf8),
                                                   status: 200, now: now)
        #expect(token.value == "t-1")
        #expect(token.isValid(at: now.addingTimeInterval(6000)))
        #expect(!token.isValid(at: now.addingTimeInterval(6950)))
    }

    @Test func readsReplyEnvelopes() throws {
        let data = try FeishuAPI.parseReply(Data(#"{"code":0,"msg":"success","data":{"message_id":"om_9"}}"#.utf8), status: 200)
        #expect(data["message_id"] as? String == "om_9")
        do {
            _ = try FeishuAPI.parseReply(Data(#"{"code":99991663,"msg":"token invalid"}"#.utf8), status: 400)
            Issue.record("expected a failure")
        } catch let failure as FeishuAPI.Failure {
            #expect(failure.isTokenExpired)
            #expect(!failure.retryable)
        }
    }

    @Test func buildsSendAndReplyRequests() throws {
        let send = FeishuAPI.sendRequest(.text("你好"), to: .chat("oc_1"), uuid: "u1", token: "t")
        #expect(send.url?.absoluteString == "https://open.feishu.cn/open-apis/im/v1/messages?receive_id_type=chat_id")
        #expect(send.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let body = try JSONSerialization.jsonObject(with: send.httpBody!) as? [String: String]
        #expect(body?["receive_id"] == "oc_1")
        #expect(body?["msg_type"] == "text")
        #expect(body?["content"] == #"{"text":"你好"}"#)
        #expect(body?["uuid"] == "u1")

        let user = FeishuAPI.sendRequest(.text("x"), to: .user(openID: "ou_1"), uuid: "u2", token: "t")
        #expect(user.url?.query == "receive_id_type=open_id")

        let reply = FeishuAPI.replyRequest(.text("ok"), to: "om_1", uuid: "u3", token: "t")
        #expect(reply.url?.absoluteString == "https://open.feishu.cn/open-apis/im/v1/messages/om_1/reply")
    }

    @Test func cardsSerializeAsInteractiveContent() throws {
        let card = FeishuCard(title: "测试", tone: .blue, blocks: ["**粗体**"], note: "来自 AgentBell")
        let content = FeishuAPI.Content.card(card)
        #expect(content.messageType == "interactive")
        let object = try JSONSerialization.jsonObject(with: Data(content.serialized.utf8)) as? [String: Any]
        #expect(object?["schema"] as? String == "2.0")
        let header = object?["header"] as? [String: Any]
        #expect(header?["template"] as? String == "blue")
        let elements = (object?["body"] as? [String: Any])?["elements"] as? [[String: Any]]
        #expect(elements?.count == 2)
        #expect(elements?.first?["tag"] as? String == "markdown")
        #expect(elements?.last?["text_size"] as? String == "notation")
    }

    @Test func reconnectsSoonThenBacksOff() {
        let config = FeishuAPI.ClientConfig(reconnectInterval: 120, reconnectNonce: 30, pingInterval: 120)
        #expect(FeishuAPI.retryDelay(attempt: 1, config: config, jitter: 0) == 1)
        #expect(FeishuAPI.retryDelay(attempt: 1, config: config, jitter: 1) == 6)
        #expect((2...7).map { FeishuAPI.retryDelay(attempt: $0, config: config, jitter: 0.5) } == [5, 15, 30, 60, 120, 120])
        #expect(FeishuAPI.retryDelay(attempt: 9, config: .init(reconnectInterval: 20), jitter: 0) == 20)
        #expect(FeishuAPI.pingInterval(config) == 120)
        #expect(FeishuAPI.pingInterval(nil) == 120)
        #expect(FeishuAPI.pingInterval(.init(pingInterval: 1)) == 10)
    }

    @Test func readsBotInfo() throws {
        let info = try FeishuAPI.parseBotInfo(Data(#"{"code":0,"msg":"ok","bot":{"app_name":"AgentBell","open_id":"ou_bot"}}"#.utf8), status: 200)
        #expect(info == .init(name: "AgentBell", openID: "ou_bot"))
    }

    @Test func readsAGroupsName() throws {
        let request = FeishuAPI.chatRequest(chatID: "oc_abc", token: "t")
        #expect(request.url?.absoluteString == "https://open.feishu.cn/open-apis/im/v1/chats/oc_abc")
        #expect(request.httpMethod == "GET")
        let name = try FeishuAPI.parseChatName(Data(#"{"code":0,"msg":"ok","data":{"name":"发布群","chat_mode":"group"}}"#.utf8), status: 200)
        #expect(name == "发布群")
        #expect(throws: FeishuAPI.Failure.self) {
            try FeishuAPI.parseChatName(Data(#"{"code":0,"msg":"ok","data":{}}"#.utf8), status: 200)
        }
    }
}

struct RemoteCommandTests {
    @Test func parsesTheFixedCommands() {
        #expect(RemoteCommand.parse("/agent") == .help)
        #expect(RemoteCommand.parse("/agent help") == .help)
        #expect(RemoteCommand.parse("帮助") == .help)
        #expect(RemoteCommand.parse("/AGENT List") == .list)
        #expect(RemoteCommand.parse("/agent status") == .status)
        #expect(RemoteCommand.parse("/agent sessions") == .sessions)
        #expect(RemoteCommand.parse("/agent session 1a2b") == .session("1a2b"))
        #expect(RemoteCommand.parse("/agent session") == .session(nil))
        #expect(RemoteCommand.parse("/agent rm -rf /") == .unknown("rm"))
        #expect(RemoteCommand.parse("hello") == .none)
        #expect(RemoteCommand.parse("请帮我 /agent list") == .none)
        #expect(RemoteCommand.parse("") == .none)
    }

    @Test func anMRLinkAsksForAReview() {
        let link = "https://gitlab.example.org/group/demo/-/merge_requests/12"
        #expect(RemoteCommand.parse(link) == .review(link))
        #expect(RemoteCommand.parse("帮忙看下 \(link) 谢谢") == .review("帮忙看下 \(link) 谢谢"))
        #expect(RemoteCommand.parse("/agent review \(link)") == .review(link))
        #expect(RemoteCommand.parse("/agent review") == .review(""))
        // Commands come first: a link after one does not start a review.
        #expect(RemoteCommand.parse("/agent session 1a2b \(link)") == .session("1a2b"))
        #expect(RemoteCommand.parse("https://gitlab.example.org/group/demo/-/issues/3") == .none)
    }
}

struct RemoteReportTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func session(_ id: String, _ state: RoundState, project: String = "ai-pet", minutes: Double = 3,
                        ended: Bool = false) -> Session {
        var session = Session(id: id, pid: 1, cwd: "/Users/dev/\(project)",
                              project: ProjectInfo(root: "/Users/dev/\(project)", branch: "feat/login"),
                              startedAt: now.addingTimeInterval(-3600), state: state,
                              stateSince: now.addingTimeInterval(-minutes * 60), detail: "想改 Secret.swift")
        session.alias = "修复登录 *按钮*"
        if ended { session.endedAt = now.addingTimeInterval(-60) }
        return session
    }

    static func report(content: Bool, tasks: [DevTask] = []) -> RemoteReport {
        RemoteReport(live: [session("aaaa1111", .working), session("bbbb2222", .waiting, project: "robot")],
                     recent: [session("cccc3333", .completed, ended: true)], tasks: tasks, showContent: content, now: now)
    }

    static func text(_ card: FeishuCard) -> String { ([card.title] + card.blocks + [card.note ?? ""]).joined(separator: "\n") }

    @Test func listPutsWaitingFirstAndHidesContentByDefault() {
        let card = Self.report(content: false).answer(.list)
        #expect(card.tone == .orange)
        let body = card.blocks[0]
        #expect(body.components(separatedBy: "\n").first?.contains("robot") == true)
        #expect(body.contains("等你 3 分"))
        #expect(body.contains("`aaaa1111`"))
        #expect(!Self.text(card).contains("修复登录"))
        #expect(!Self.text(card).contains("Secret.swift"))
    }

    @Test func contentIsEscapedWhenShown() {
        let card = Self.report(content: true).answer(.list)
        #expect(card.blocks[0].contains("修复登录 \\*按钮\\*"))
    }

    @Test func sessionsAddsTheClosedOnes() {
        let card = Self.report(content: false).answer(.sessions)
        #expect(card.blocks[0].contains("cccc3333"))
        #expect(card.blocks[0].contains("已关闭"))
    }

    @Test func sessionFindsByPrefixOrByRepliedCard() {
        let report = Self.report(content: false)
        #expect(report.answer(.session("bbbb")).title == "等你：robot")
        #expect(report.answer(.session(nil), about: "aaaa1111").title == "在工作：ai-pet")
        #expect(report.answer(.session(nil)).title == "要看哪个会话")
        #expect(report.answer(.session("zzzz")).title == "找不到这个会话")
        #expect(report.answer(.session("")).title.hasPrefix("有 3 个会话"))
    }

    @Test func statusCountsSessionsAndTasks() {
        let tasks = [DevTask(title: "登录页", status: .inProgress, createdAt: Self.now),
                     DevTask(title: "旧任务", status: .done, createdAt: Self.now)]
        let hidden = Self.report(content: false, tasks: tasks).answer(.status)
        #expect(hidden.blocks[0].contains("等你 1"))
        #expect(hidden.blocks[0].contains("在工作 1"))
        #expect(hidden.blocks[1] == "开发任务：待开始 1")
        let shown = Self.report(content: true, tasks: tasks).answer(.status)
        #expect(shown.blocks[1].contains("登录页"))
        #expect(!shown.blocks[1].contains("旧任务"))
    }

    @Test func unknownCommandsAreNamedNotRun() {
        let card = Self.report(content: false).answer(.unknown("rm"))
        #expect(card.title == "不认识这条指令")
        #expect(card.blocks[0].contains("`rm`"))
    }

    @Test func noticesUseThePrivacyTitle() {
        let session = Self.session("bbbb2222", .waiting, project: "robot")
        let notice = Notice(session: session.id, kind: .waiting, title: "robot 等你确认", subtitle: session.title,
                            body: session.detail, privacyTitle: "robot 等你确认")
        let hidden = Self.report(content: false).notice(notice, session: session)
        #expect(hidden.title == "robot 等你确认")
        #expect(hidden.tone == .orange)
        #expect(!Self.text(hidden).contains("Secret.swift"))
        #expect(hidden.note?.contains("bbbb2222") == true)
        let shown = Self.report(content: true).notice(notice, session: session)
        #expect(Self.text(shown).contains("Secret.swift"))
    }

    @Test func repliesAreRead() throws {
        let data = FeishuEventTests.envelope(chatType: "p2p", content: #"{"text":"/agent session"}"#)
        let patched = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""parent_id":"""#, with: #""parent_id":"om_card""#)
        guard case .message(let message, _) = try FeishuEvent.parse(Data(patched.utf8), appID: FeishuEventTests.appID, botOpenID: nil) else {
            Issue.record("not a message")
            return
        }
        #expect(message.repliesTo == "om_card")
    }
}
