import BellCore
import Foundation

/// Every call LUMO makes to Feishu's open platform goes through here: the long
/// connection's endpoint, the tenant token, the bot's own info and sending messages.
/// The token is cached and fetched again once before it lapses or when Feishu says it
/// is no longer valid.
actor FeishuClient {
    private let appID: String
    private let appSecret: String
    private let session: URLSession
    private var token: FeishuAPI.TenantToken?

    init(appID: String, appSecret: String, session: URLSession = FeishuClient.session) {
        self.appID = appID
        self.appSecret = appSecret
        self.session = session
    }

    /// No cache, no cookies: nothing from Feishu is kept on disk by the URL loading system.
    static let session = URLSession(configuration: .ephemeral)

    func endpoint() async throws -> FeishuAPI.Endpoint {
        let (data, status) = try await load(FeishuAPI.endpointRequest(appID: appID, appSecret: appSecret))
        return try FeishuAPI.parseEndpoint(data, status: status)
    }

    func botInfo() async throws -> FeishuAPI.BotInfo {
        try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.botInfoRequest(token: token))
            return try FeishuAPI.parseBotInfo(data, status: status)
        }
    }

    func chatName(chatID: String) async throws -> String {
        try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.chatRequest(chatID: chatID, token: token))
            return try FeishuAPI.parseChatName(data, status: status)
        }
    }

    /// The latest `limit` messages of a chat sent in the query's range, oldest first.
    /// `truncated` when there were more.
    func messages(chatID: String, query: ChatHistory.Query) async throws -> (entries: [ChatHistory.Entry], truncated: Bool) {
        var entries: [ChatHistory.Entry] = []
        var page: String?
        repeat {
            let (batch, next) = try await authorized { [page] token in
                let request = FeishuAPI.messagesRequest(chatID: chatID, start: query.start, end: query.end, pageToken: page, token: token)
                let (data, status) = try await self.load(request)
                return try FeishuAPI.parseMessages(data, status: status)
            }
            entries += batch
            page = next
        } while page != nil && entries.count < query.limit
        return (Array(entries.prefix(query.limit).reversed()), page != nil || entries.count > query.limit)
    }

    /// One message by id; nil when Feishu has it as deleted.
    func message(_ messageID: String) async throws -> ChatHistory.Entry? {
        try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.messageRequest(messageID, token: token))
            return try FeishuAPI.parseMessages(data, status: status).entries.first
        }
    }

    /// Names of a group's people by open_id, at most `pages` pages of 100.
    func memberNames(chatID: String, pages: Int = 5) async throws -> [String: String] {
        var names: [String: String] = [:]
        var page: String?
        for _ in 0..<pages {
            let (batch, next) = try await authorized { [page] token in
                let (data, status) = try await self.load(FeishuAPI.membersRequest(chatID: chatID, pageToken: page, token: token))
                return try FeishuAPI.parseMembers(data, status: status)
            }
            names.merge(batch) { first, _ in first }
            page = next
            if page == nil { break }
        }
        return names
    }

    /// A document's title, revision and plain text. A wiki page is followed to the document
    /// it holds; anything but a docx there is refused. Read as the app, or as the person
    /// whose `userToken` it is.
    func document(_ link: FeishuDocument.Link, url: String, userToken: String? = nil) async throws
        -> (info: FeishuDocument.Info, text: String) {
        // A user's token is not the app's to renew: a stale one just fails.
        func call<T: Sendable>(_ body: @Sendable (String) async throws -> T) async throws -> T {
            if let userToken { return try await body(userToken) }
            return try await authorized(body)
        }
        let id: String
        let wikiTitle: String
        switch link {
        case .docx(let token):
            id = token
            wikiTitle = ""
        case .wiki(let token):
            let node = try await call { auth in
                let (data, status) = try await self.load(FeishuAPI.wikiNodeRequest(token: token, auth: auth))
                return try FeishuAPI.parseWikiNode(data, status: status)
            }
            guard node.type == "docx" else { throw ChatFailure("这个知识库页面不是文档（是 \(node.type)），只能读文档") }
            id = node.token
            wikiTitle = node.title
        }
        let meta = try await call { [id] token in
            let (data, status) = try await self.load(FeishuAPI.documentRequest(id: id, token: token))
            return try FeishuAPI.parseDocument(data, status: status)
        }
        let text = try await call { [id] token in
            let (data, status) = try await self.load(FeishuAPI.documentTextRequest(id: id, token: token))
            return try FeishuAPI.parseDocumentText(data, status: status)
        }
        let title = meta.title.isEmpty ? wikiTitle : meta.title
        return (FeishuDocument.Info(id: id, title: title.isEmpty ? "未命名文档" : title, url: url, revision: meta.revision), text)
    }

    /// A link for one person to let the app act as them, within `scope`.
    func deviceAuthorization(scope: String) async throws -> FeishuUserAuth.DeviceCode {
        let (data, status) = try await load(FeishuUserAuth.deviceAuthorizationRequest(appID: appID, appSecret: appSecret, scope: scope))
        return try FeishuUserAuth.parseDeviceAuthorization(data, status: status)
    }

    /// Whether that person has agreed yet to what was `asked`.
    func pollDeviceToken(_ code: String, asked: String) async throws -> FeishuUserAuth.TokenReply {
        let (data, status) = try await load(FeishuUserAuth.deviceTokenRequest(appID: appID, appSecret: appSecret, deviceCode: code))
        return FeishuUserAuth.parseToken(data, status: status, asked: asked)
    }

    func refreshUserToken(_ refreshToken: String) async throws -> FeishuUserAuth.TokenReply {
        let (data, status) = try await load(FeishuUserAuth.refreshRequest(appID: appID, appSecret: appSecret, refreshToken: refreshToken))
        return FeishuUserAuth.parseToken(data, status: status)
    }

    /// The meetings in a person's own primary calendar, read with their token.
    func meetings(in range: FeishuCalendar.Range, userToken: String) async throws -> [FeishuCalendar.Meeting] {
        let (primary, status) = try await load(FeishuCalendar.primaryRequest(token: userToken))
        let calendarID = try FeishuCalendar.parsePrimaryID(primary, status: status)
        let (data, listed) = try await load(FeishuCalendar.instancesRequest(calendarID: calendarID, range: range, token: userToken))
        return try FeishuCalendar.parseMeetings(data, status: listed)
    }

    /// The open_id a user token belongs to.
    func openID(ofUserToken token: String) async throws -> String {
        let (data, status) = try await load(FeishuUserAuth.userInfoRequest(token: token))
        return try FeishuUserAuth.parseOpenID(data, status: status)
    }

    /// A new message. Returns its message id.
    @discardableResult
    func send(_ content: FeishuAPI.Content, to recipient: FeishuAPI.Recipient) async throws -> String {
        let uuid = UUID().uuidString
        return try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.sendRequest(content, to: recipient, uuid: uuid, token: token))
            return try FeishuAPI.parseReply(data, status: status)["message_id"] as? String ?? ""
        }
    }

    /// An answer quoted under `messageID`. Returns the answer's message id.
    @discardableResult
    func reply(_ content: FeishuAPI.Content, to messageID: String) async throws -> String {
        let uuid = UUID().uuidString
        return try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.replyRequest(content, to: messageID, uuid: uuid, token: token))
            return try FeishuAPI.parseReply(data, status: status)["message_id"] as? String ?? ""
        }
    }

    /// An emoji on a message. Returns the reaction's id, to take it off again.
    func addReaction(to messageID: String, emoji: String) async throws -> String {
        try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.addReactionRequest(to: messageID, emoji: emoji, token: token))
            return try FeishuAPI.parseReactionID(data, status: status)
        }
    }

    func removeReaction(from messageID: String, reaction: String) async throws {
        try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.removeReactionRequest(from: messageID, reaction: reaction, token: token))
            _ = try FeishuAPI.parseReply(data, status: status)
        }
    }

    /// A card entity, which can be sent with `.cardEntity` and updated afterwards.
    func createCard(_ card: FeishuCard) async throws -> String {
        try await authorized { token in
            let (data, status) = try await self.load(FeishuAPI.createCardRequest(card, token: token))
            return try FeishuAPI.parseCardID(data, status: status)
        }
    }

    /// Replaces the text of one element of a card entity.
    func updateText(card: String, element: String, content: String, sequence: Int) async throws {
        let uuid = UUID().uuidString
        try await authorized { token in
            let request = FeishuAPI.elementContentRequest(card: card, element: element, content: content,
                                                          sequence: sequence, uuid: uuid, token: token)
            let (data, status) = try await self.load(request)
            _ = try FeishuAPI.parseReply(data, status: status)
        }
    }

    /// Ends a card entity's streaming mode, with the chat list's preview.
    func stopStreaming(card: String, summary: String, sequence: Int) async throws {
        let uuid = UUID().uuidString
        try await authorized { token in
            let request = FeishuAPI.stopStreamingRequest(card: card, summary: summary, sequence: sequence, uuid: uuid, token: token)
            let (data, status) = try await self.load(request)
            _ = try FeishuAPI.parseReply(data, status: status)
        }
    }

    /// Runs `call` with a valid token; once more with a new token if Feishu says the old
    /// one has expired. The same `uuid` makes that second send arrive only once.
    private func authorized<T: Sendable>(_ call: @Sendable (String) async throws -> T) async throws -> T {
        do {
            return try await call(try await tenantToken())
        } catch let failure as FeishuAPI.Failure where failure.isTokenExpired {
            token = nil
            return try await call(try await tenantToken())
        }
    }

    private func tenantToken() async throws -> String {
        if let token, token.isValid() { return token.value }
        let (data, status) = try await load(FeishuAPI.tenantTokenRequest(appID: appID, appSecret: appSecret))
        let fresh = try FeishuAPI.parseTenantToken(data, status: status)
        token = fresh
        return fresh.value
    }

    /// Transport errors become retryable failures whose text never holds the request.
    private func load(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError {
            throw FeishuAPI.Failure(code: error.errorCode, message: Self.describe(error), retryable: true)
        }
    }

    nonisolated static func describe(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost: "网络不可用"
        case .timedOut: "连接飞书超时"
        case .cannotFindHost, .dnsLookupFailed: "找不到飞书服务器"
        case .cancelled: "已取消"
        default: "网络错误（\(error.code.rawValue)）"
        }
    }
}
