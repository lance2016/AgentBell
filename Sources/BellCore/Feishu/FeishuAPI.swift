import Foundation

/// Requests and replies of Feishu's open platform (China, open.feishu.cn), without any IO.
public enum FeishuAPI {
    public static let baseURL = URL(string: "https://open.feishu.cn")!

    /// A failure Feishu reported, or one on the way there.
    public struct Failure: Error, Equatable, LocalizedError, Sendable {
        public let code: Int
        public let message: String
        /// Worth trying again later; false for wrong credentials or a missing permission.
        public let retryable: Bool

        public init(code: Int, message: String, retryable: Bool) {
            self.code = code
            self.message = message
            self.retryable = retryable
        }

        /// Negative codes are failures on the way, such as no network: their message says it all.
        public var errorDescription: String? {
            if code < 0 { return message }
            if let hint = FeishuAPI.hint(for: code) { return "\(hint)（\(code)）" }
            return message.isEmpty ? "飞书返回错误 \(code)" : "飞书返回错误 \(code)：\(message)"
        }

        /// The tenant token is missing, invalid or expired: fetch a new one and try once more.
        public var isTokenExpired: Bool { [99_991_661, 99_991_663, 99_991_668].contains(code) }
    }

    /// Codes worth a plain sentence. The rest show Feishu's own message.
    static func hint(for code: Int) -> String? {
        switch code {
        case 10003, 10014: "App ID 或 App Secret 不对"
        case 99_991_672, 99_991_679: "应用缺少这项权限，在飞书开放平台开通后发布新版本"
        case 230_002: "机器人不在这个群里"
        case 230_013: "对方不在应用的可用范围内"
        case 99_991_400: "请求太频繁，稍后再试"
        case 1_000_040_350: "这个应用的长连接数已到上限，先断开别处的连接"
        default: nil
        }
    }

    // MARK: Long connection

    /// What the server asks of the client: how often to ping, how to reconnect.
    public struct ClientConfig: Equatable, Sendable, Decodable {
        public var reconnectCount: Int?
        public var reconnectInterval: Int?
        public var reconnectNonce: Int?
        public var pingInterval: Int?

        enum CodingKeys: String, CodingKey {
            case reconnectCount = "ReconnectCount"
            case reconnectInterval = "ReconnectInterval"
            case reconnectNonce = "ReconnectNonce"
            case pingInterval = "PingInterval"
        }

        public init(reconnectCount: Int? = nil, reconnectInterval: Int? = nil, reconnectNonce: Int? = nil,
                    pingInterval: Int? = nil) {
            self.reconnectCount = reconnectCount
            self.reconnectInterval = reconnectInterval
            self.reconnectNonce = reconnectNonce
            self.pingInterval = pingInterval
        }
    }

    /// Seconds before reconnect attempt `attempt` (from 1): a short random wait first, so
    /// many clients do not return at once, then longer gaps up to the server's interval.
    /// `jitter` is a number in 0..<1.
    public static func retryDelay(attempt: Int, config: ClientConfig?, jitter: Double) -> TimeInterval {
        let ceiling = TimeInterval(max(config?.reconnectInterval ?? 120, 5))
        guard attempt > 1 else {
            let nonce = TimeInterval(min(max(config?.reconnectNonce ?? 5, 1), 5))
            return 1 + nonce * min(max(jitter, 0), 1)
        }
        let steps: [TimeInterval] = [5, 15, 30, 60]
        return min(steps[min(attempt - 2, steps.count - 1)] * (attempt - 2 >= steps.count ? 2 : 1), ceiling)
    }

    /// How often to ping; the server's choice, kept between 10 s and 5 min.
    public static func pingInterval(_ config: ClientConfig?) -> TimeInterval {
        TimeInterval(min(max(config?.pingInterval ?? 120, 10), 300))
    }

    public struct Endpoint: Equatable, Sendable {
        public let url: URL
        public let config: ClientConfig?
        /// `service_id` from the URL, which every ping must carry.
        public var serviceID: Int32 {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "service_id" }?.value.flatMap { Int32($0) } ?? 0
        }
    }

    /// `POST /callback/ws/endpoint`: trades the app's credentials for a WebSocket URL.
    public static func endpointRequest(appID: String, appSecret: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("callback/ws/endpoint"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("zh", forHTTPHeaderField: "locale")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["AppID": appID, "AppSecret": appSecret])
        request.timeoutInterval = 15
        return request
    }

    public static func parseEndpoint(_ data: Data, status: Int) throws -> Endpoint {
        struct Reply: Decodable {
            struct Payload: Decodable {
                let URL: String?
                let ClientConfig: ClientConfig?
            }
            let code: Int?
            let msg: String?
            let data: Payload?
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard status == 200 else {
            throw Failure(code: reply?.code ?? status, message: reply?.msg ?? "HTTP \(status)", retryable: status >= 500 || status == 429)
        }
        guard let reply else { throw Failure(code: -1, message: "飞书的回复读不懂", retryable: true) }
        let code = reply.code ?? -1
        guard code == 0 else {
            // 1: busy; 1000040343: the server's own trouble. Anything else is the client's.
            throw Failure(code: code, message: reply.msg ?? "", retryable: code == 1 || code == 1_000_040_343)
        }
        guard let raw = reply.data?.URL, let url = URL(string: raw), ["ws", "wss"].contains(url.scheme ?? "") else {
            throw Failure(code: -1, message: "飞书没有给出连接地址", retryable: true)
        }
        return Endpoint(url: url, config: reply.data?.ClientConfig)
    }

    /// The WebSocket handshake was refused: read the reason from its headers.
    public static func handshakeFailure(status: Int, headers: [String: String]) -> Failure {
        let code = headers["Handshake-Status"].flatMap(Int.init) ?? status
        let message = headers["Handshake-Msg"] ?? "HTTP \(status)"
        let authCode = headers["Handshake-Autherrcode"].flatMap(Int.init)
        if code == 514, authCode == 1_000_040_350 {
            return Failure(code: 1_000_040_350, message: message, retryable: false)
        }
        return Failure(code: code, message: message, retryable: code != 403)
    }

    // MARK: Open API

    /// `POST /open-apis/auth/v3/tenant_access_token/internal`.
    public static func tenantTokenRequest(appID: String, appSecret: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("open-apis/auth/v3/tenant_access_token/internal"))
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["app_id": appID, "app_secret": appSecret])
        request.timeoutInterval = 15
        return request
    }

    public struct TenantToken: Equatable, Sendable {
        public let value: String
        public let expiresAt: Date

        /// Refreshed five minutes early, so a request never carries one about to lapse.
        public func isValid(at now: Date = Date()) -> Bool { now < expiresAt.addingTimeInterval(-300) }
    }

    public static func parseTenantToken(_ data: Data, status: Int, now: Date = Date()) throws -> TenantToken {
        struct Reply: Decodable {
            let code: Int?
            let msg: String?
            let tenant_access_token: String? // swiftlint:disable:this identifier_name
            let expire: Int?
        }
        let reply = try check(Reply.self, data, status: status, code: \.code, message: \.msg)
        guard let token = reply.tenant_access_token, !token.isEmpty else {
            throw Failure(code: -1, message: "飞书没有返回 tenant_access_token", retryable: true)
        }
        return TenantToken(value: token, expiresAt: now.addingTimeInterval(TimeInterval(reply.expire ?? 7200)))
    }

    /// An authorized call to the open API, JSON in and out.
    public static func request(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil,
                               token: String) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        request.timeoutInterval = 15
        return request
    }

    /// The `{"code":0,"msg":"success","data":{…}}` envelope every open API reply uses.
    public static func parseReply(_ data: Data, status: Int) throws -> [String: Any] {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let code = object?["code"] as? Int
        guard let object, code == 0 else {
            let message = object?["msg"] as? String ?? "HTTP \(status)"
            let resolved = code ?? (status == 200 ? -1 : status)
            throw Failure(code: resolved, message: message, retryable: status >= 500 || status == 429 || resolved == 99_991_400)
        }
        return object["data"] as? [String: Any] ?? [:]
    }

    private static func check<Reply: Decodable>(_ type: Reply.Type, _ data: Data, status: Int,
                                                 code: KeyPath<Reply, Int?>, message: KeyPath<Reply, String?>) throws -> Reply {
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        let resolved = reply?[keyPath: code] ?? (status == 200 ? -1 : status)
        guard let reply, resolved == 0 else {
            throw Failure(code: resolved, message: reply?[keyPath: message] ?? "HTTP \(status)",
                          retryable: status >= 500 || status == 429)
        }
        return reply
    }

    // MARK: Messages

    /// What a bot can send: plain text, a card (`msg_type` interactive), or a card entity
    /// made with `createCardRequest`, by its id.
    public enum Content: Equatable, Sendable {
        case text(String)
        case card(FeishuCard)
        case cardEntity(String)

        public var messageType: String {
            switch self {
            case .text: "text"
            case .card, .cardEntity: "interactive"
            }
        }

        /// `content` is a JSON object written into a string.
        public var serialized: String {
            switch self {
            case .text(let text): Self.json(["text": text])
            case .card(let card): Self.json(card.json)
            case .cardEntity(let id): Self.json(["type": "card", "data": ["card_id": id]])
            }
        }

        private static func json(_ object: [String: Any]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Who a new message goes to.
    public enum Recipient: Equatable, Sendable {
        case chat(String)
        case user(openID: String)
        /// Someone who may never have written to the bot, by their company email. Needs
        /// no contact permission, only that they are in the app's 可用范围.
        case email(String)

        var idType: String {
            switch self {
            case .chat: "chat_id"
            case .user: "open_id"
            case .email: "email"
            }
        }

        var id: String {
            switch self {
            case .chat(let id), .user(let id), .email(let id): id
            }
        }
    }

    /// `POST /open-apis/im/v1/messages`. `uuid` makes a retried send arrive once.
    public static func sendRequest(_ content: Content, to recipient: Recipient, uuid: String, token: String) -> URLRequest {
        request("POST", "open-apis/im/v1/messages", query: ["receive_id_type": recipient.idType],
                body: ["receive_id": recipient.id, "msg_type": content.messageType, "content": content.serialized, "uuid": uuid],
                token: token)
    }

    /// `POST /open-apis/im/v1/messages/{message_id}/reply`.
    public static func replyRequest(_ content: Content, to messageID: String, uuid: String, token: String) -> URLRequest {
        let id = messageID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-"))) ?? messageID
        return request("POST", "open-apis/im/v1/messages/\(id)/reply",
                       body: ["msg_type": content.messageType, "content": content.serialized, "uuid": uuid], token: token)
    }

    /// `GET /open-apis/bot/v3/info`: the bot's own name and open_id. This reply has no
    /// `data`; the fields sit under `bot`.
    public static func botInfoRequest(token: String) -> URLRequest {
        request("GET", "open-apis/bot/v3/info", token: token)
    }

    public struct BotInfo: Equatable, Sendable {
        public let name: String
        public let openID: String
    }

    public static func parseBotInfo(_ data: Data, status: Int) throws -> BotInfo {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let object, object["code"] as? Int == 0 else {
            throw Failure(code: object?["code"] as? Int ?? status, message: object?["msg"] as? String ?? "HTTP \(status)",
                          retryable: status >= 500)
        }
        let bot = object["bot"] as? [String: Any] ?? [:]
        guard let openID = bot["open_id"] as? String, !openID.isEmpty else {
            throw Failure(code: -1, message: "飞书没有返回机器人信息", retryable: true)
        }
        return BotInfo(name: bot["app_name"] as? String ?? "", openID: openID)
    }
}

extension FeishuAPI {
    public enum ToastKind: String, Sendable {
        case success, info, warning, error
    }

    /// The answer to a button click, sent back in the acknowledgement: a toast, and the
    /// card to show in place of the clicked one, if it changes.
    public static func cardAnswer(toast: String, kind: ToastKind, card: FeishuCard?) -> Data {
        var answer: [String: Any] = ["toast": ["type": kind.rawValue, "content": toast]]
        if let card { answer["card"] = ["type": "raw", "data": card.json] }
        return (try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// A group the bot is in. Needs the app's 获取群组信息 permission.
    public static func chatRequest(chatID: String, token: String) -> URLRequest {
        let id = chatID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-"))) ?? chatID
        return request("GET", "open-apis/im/v1/chats/\(id)", query: [:], token: token)
    }

    public static func parseChatName(_ data: Data, status: Int) throws -> String {
        guard let name = try parseReply(data, status: status)["name"] as? String, !name.isEmpty else {
            throw Failure(code: -1, message: "飞书没有返回群名", retryable: false)
        }
        return name
    }
}

/// A message card in Feishu's JSON 2.0 layout: a coloured header, a few markdown blocks,
/// a row of buttons and a grey note.
public struct FeishuCard: Equatable, Sendable {
    public enum Tone: String, Sendable {
        case blue, green, orange, red, grey
    }

    /// Empty means no header.
    public var title: String
    public var tone: Tone
    /// Each a markdown block, Feishu's markdown subset.
    public var blocks: [String]
    /// Small grey text at the bottom.
    public var note: String?
    /// A row of buttons under the text. A click comes back as `card.action.trigger` with
    /// the button's value.
    public var buttons: [Button]
    /// Set for a card whose first block is written as it arrives: that block gets this
    /// element id, and the card starts in streaming mode. Only a card entity streams.
    public var streamingElement: String?
    /// Fields filled in on the card and sent back together by one of its buttons.
    public var form: Form?

    /// A form: its fields, then its buttons. A click on a button comes back with the
    /// button's name and every field's value, by field name.
    public struct Form: Equatable, Sendable {
        public enum Field: Equatable, Sendable {
            case text(name: String, label: String, value: String, placeholder: String = "", multiline: Bool = false,
                      required: Bool = false)
            case choice(name: String, label: String, options: [Option], selected: String?)
            /// Several options at once; comes back joined with commas.
            case choices(name: String, label: String, options: [Option], selected: [String], required: Bool = false)
        }

        public struct Option: Equatable, Sendable {
            public let value: String
            public let title: String

            public init(value: String, title: String) {
                self.value = value
                self.title = title
            }
        }

        public struct Submit: Equatable, Sendable {
            public let name: String
            public let text: String
            public let style: Button.Style

            public init(name: String, text: String, style: Button.Style = .default) {
                self.name = name
                self.text = text
                self.style = style
            }
        }

        public var fields: [Field]
        public var buttons: [Submit]

        public init(fields: [Field], buttons: [Submit]) {
            self.fields = fields
            self.buttons = buttons
        }

        var json: [String: Any] {
            var elements: [[String: Any]] = fields.flatMap { field -> [[String: Any]] in
                switch field {
                case .text(let name, let label, let value, let placeholder, let multiline, let required):
                    var input: [String: Any] = ["tag": "input", "name": name, "default_value": value, "width": "fill",
                                                "label": ["tag": "plain_text", "content": label], "label_position": "top",
                                                "max_length": 1000, "required": required]
                    if !placeholder.isEmpty { input["placeholder"] = ["tag": "plain_text", "content": placeholder] }
                    if multiline {
                        input["input_type"] = "multiline_text"
                        input["rows"] = 2
                        input["auto_resize"] = true
                        input["max_rows"] = 8
                    }
                    return [input]
                case .choice(let name, let label, let options, let selected):
                    var select: [String: Any] = ["tag": "select_static", "name": name,
                                                 "options": options.map { ["text": ["tag": "plain_text", "content": $0.title],
                                                                           "value": $0.value] }]
                    if let selected { select["initial_option"] = selected }
                    // A select has no label of its own.
                    return [["tag": "markdown", "content": label, "text_size": "notation"], select]
                case .choices(let name, let label, let options, let selected, let required):
                    let select: [String: Any] = ["tag": "multi_select_static", "name": name, "width": "fill",
                                                 "required": required, "selected_values": selected,
                                                 "options": options.map { ["text": ["tag": "plain_text", "content": $0.title],
                                                                           "value": $0.value] }]
                    return [["tag": "markdown", "content": label, "text_size": "notation"], select]
                }
            }
            elements.append(["tag": "column_set", "flex_mode": "flow", "horizontal_spacing": "small",
                             "columns": buttons.map { button in
                                 ["tag": "column", "width": "auto", "elements": [[
                                     "tag": "button", "name": button.name, "form_action_type": "submit",
                                     "text": ["tag": "plain_text", "content": button.text], "type": button.style.type,
                                 ] as [String: Any]]] as [String: Any]
                             }])
            return ["tag": "form", "name": "form", "elements": elements]
        }
    }

    public struct Button: Equatable, Sendable {
        public enum Style: String, Sendable {
            case primary, `default`, danger

            /// One main action filled, the rest outlined, refusals red.
            var type: String {
                switch self {
                case .primary: "primary_filled"
                case .default: "default"
                case .danger: "danger"
                }
            }
        }

        public let text: String
        public let style: Style
        public let value: [String: String]

        public init(_ text: String, style: Style = .default, value: [String: String]) {
            self.text = text
            self.style = style
            self.value = value
        }
    }

    public init(title: String, tone: Tone, blocks: [String], note: String? = nil, buttons: [Button] = [],
                streamingElement: String? = nil, form: Form? = nil) {
        self.title = title
        self.tone = tone
        self.blocks = blocks
        self.note = note
        self.buttons = buttons
        self.streamingElement = streamingElement
        self.form = form
    }

    /// What a chat list shows for a card while it streams.
    public static let streamingSummary = "正在回复…"

    var json: [String: Any] {
        var elements: [[String: Any]] = blocks.enumerated().map { index, block in
            var element: [String: Any] = ["tag": "markdown", "content": block]
            if index == 0, let streamingElement { element["element_id"] = streamingElement }
            return element
        }
        if let form { elements.append(form.json) }
        if !buttons.isEmpty {
            // Side by side, wrapping on a narrow screen.
            elements.append(["tag": "column_set", "flex_mode": "flow", "horizontal_spacing": "small",
                             "columns": buttons.map { button in
                                 ["tag": "column", "width": "auto", "elements": [[
                                     "tag": "button", "text": ["tag": "plain_text", "content": button.text],
                                     "type": button.style.type, "behaviors": [["type": "callback", "value": button.value]],
                                 ] as [String: Any]]] as [String: Any]
                             }])
        }
        if let note {
            elements.append(["tag": "markdown", "content": "<font color='grey'>\(note)</font>", "text_size": "notation"])
        }
        var config: [String: Any] = ["update_multi": true, "width_mode": "default"]
        if streamingElement != nil {
            config["streaming_mode"] = true
            config["summary"] = ["content": Self.streamingSummary]
            config["streaming_config"] = ["print_frequency_ms": ["default": 50], "print_step": ["default": 2],
                                          "print_strategy": "fast"]
        }
        var card: [String: Any] = ["schema": "2.0", "config": config, "body": ["elements": elements]]
        // No title, no header: a small-talk answer reads as a plain reply.
        if !title.isEmpty {
            card["header"] = ["title": ["tag": "plain_text", "content": title], "template": tone.rawValue]
        }
        return card
    }
}

extension FeishuAPI {
    /// `POST /open-apis/im/v1/messages/{message_id}/reactions`: an emoji on a message, such
    /// as `OnIt`. Needs `im:message.reactions:write_only`.
    public static func addReactionRequest(to messageID: String, emoji: String, token: String) -> URLRequest {
        request("POST", "open-apis/im/v1/messages/\(escapePath(messageID))/reactions",
                body: ["reaction_type": ["emoji_type": emoji]], token: token)
    }

    public static func parseReactionID(_ data: Data, status: Int) throws -> String {
        guard let id = try parseReply(data, status: status)["reaction_id"] as? String, !id.isEmpty else {
            throw Failure(code: -1, message: "飞书没有返回表情 ID", retryable: false)
        }
        return id
    }

    public static func removeReactionRequest(from messageID: String, reaction: String, token: String) -> URLRequest {
        request("DELETE", "open-apis/im/v1/messages/\(escapePath(messageID))/reactions/\(escapePath(reaction))", token: token)
    }

    /// `POST /open-apis/cardkit/v1/cards`: a card entity, which can be updated piece by
    /// piece after it is sent. Needs `cardkit:card:write`.
    public static func createCardRequest(_ card: FeishuCard, token: String) -> URLRequest {
        request("POST", "open-apis/cardkit/v1/cards", body: ["type": "card_json", "data": jsonString(card.json)], token: token)
    }

    public static func parseCardID(_ data: Data, status: Int) throws -> String {
        guard let id = try parseReply(data, status: status)["card_id"] as? String, !id.isEmpty else {
            throw Failure(code: -1, message: "飞书没有返回卡片 ID", retryable: false)
        }
        return id
    }

    /// `PUT …/cards/{card_id}/elements/{element_id}/content`: the element's whole text.
    /// When the old text starts the new one, Feishu types out the rest.
    public static func elementContentRequest(card: String, element: String, content: String, sequence: Int,
                                             uuid: String, token: String) -> URLRequest {
        request("PUT", "open-apis/cardkit/v1/cards/\(escapePath(card))/elements/\(escapePath(element))/content",
                body: ["content": content, "sequence": sequence, "uuid": uuid], token: token)
    }

    /// `PATCH …/cards/{card_id}/settings`: streaming off, and the chat list's preview.
    public static func stopStreamingRequest(card: String, summary: String, sequence: Int, uuid: String, token: String) -> URLRequest {
        let settings: [String: Any] = ["config": ["streaming_mode": false, "summary": ["content": summary]]]
        return request("PATCH", "open-apis/cardkit/v1/cards/\(escapePath(card))/settings",
                       body: ["settings": jsonString(settings), "sequence": sequence, "uuid": uuid], token: token)
    }

    static func jsonString(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func escapePath(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-"))) ?? id
    }
}
