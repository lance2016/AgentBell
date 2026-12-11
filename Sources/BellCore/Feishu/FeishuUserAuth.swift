import Foundation

/// Acting as the person who asked: reading documents not shared with the bot, and their
/// own calendar. Each person grants it with the OAuth device flow: they open a link in
/// Feishu and agree, while this Mac polls for the token. Nothing has to call back to this
/// Mac. A later grant asks for what the earlier one had and what is needed now.
public enum FeishuUserAuth {
    public static let accountsURL = URL(string: "https://accounts.feishu.cn")!
    /// Reading documents and wiki pages.
    public static let documentScopes: Set<String> = ["docx:document:readonly", "wiki:wiki:readonly"]
    /// Reading the person's own calendar and its meetings.
    public static let calendarScopes: Set<String> = ["calendar:calendar:readonly"]
    /// Brings a refresh token, so a grant lasts beyond two hours.
    static let offlineAccess = "offline_access"

    /// What to ask for: what the person granted before and what is needed now.
    public static func scope(needing needed: Set<String>, granted: Grant?) -> String {
        needed.union(granted?.scopes ?? []).union([offlineAccess]).sorted().joined(separator: " ")
    }

    /// One person's tokens.
    public struct Grant: Codable, Equatable, Sendable {
        public var accessToken: String
        public var expiresAt: Date
        public var refreshToken: String
        public var refreshExpiresAt: Date
        public var grantedAt: Date
        /// The permissions agreed to, space separated as Feishu writes them. Nil for grants
        /// from before it was kept, which were for documents only.
        public var scope: String?

        public init(accessToken: String, expiresAt: Date, refreshToken: String, refreshExpiresAt: Date, grantedAt: Date,
                    scope: String? = nil) {
            self.accessToken = accessToken
            self.expiresAt = expiresAt
            self.refreshToken = refreshToken
            self.refreshExpiresAt = refreshExpiresAt
            self.grantedAt = grantedAt
            self.scope = scope
        }

        public var scopes: Set<String> {
            guard let scope else { return FeishuUserAuth.documentScopes }
            return Set(scope.split(separator: " ").map(String.init))
        }

        public func covers(_ needed: Set<String>) -> Bool { needed.isSubset(of: scopes) }

        /// Five minutes early, so a request never carries one about to lapse.
        public func isUsable(at now: Date = Date()) -> Bool { now < expiresAt.addingTimeInterval(-300) }
        public func canRefresh(at now: Date = Date()) -> Bool { !refreshToken.isEmpty && now < refreshExpiresAt }
    }

    /// What the person is sent to agree on, and what to poll with.
    public struct DeviceCode: Equatable, Sendable {
        public let deviceCode: String
        public let url: String
        public let expiresIn: Int
        public let interval: Int
    }

    /// One answer of the token endpoint.
    public enum TokenReply: Equatable, Sendable {
        case granted(Grant)
        /// Not agreed yet; `slowDown` asks for a longer wait.
        case pending(slowDown: Bool)
        /// Refused, expired or broken: no use asking again with the same code.
        case failed(String)
        /// The server did not answer for now (5xx, 429, or no JSON): ask again later.
        case unavailable(String)
    }

    /// `POST /oauth/v1/device_authorization` on the accounts host.
    public static func deviceAuthorizationRequest(appID: String, appSecret: String, scope: String) -> URLRequest {
        var request = form(accountsURL.appendingPathComponent("oauth/v1/device_authorization"),
                           ["client_id": appID, "scope": scope])
        let basic = Data("\(appID):\(appSecret)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        return request
    }

    public static func parseDeviceAuthorization(_ data: Data, status: Int) throws -> DeviceCode {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = object["device_code"] as? String ?? ""
        let url = (object["verification_uri_complete"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? object["verification_uri"] as? String ?? ""
        guard status < 400, object["error"] == nil, !code.isEmpty, !url.isEmpty else {
            throw FeishuAPI.Failure(code: status, message: describe(object, fallback: "飞书没有给出授权链接"), retryable: status >= 500)
        }
        return DeviceCode(deviceCode: code, url: url, expiresIn: object["expires_in"] as? Int ?? 240,
                          interval: max(object["interval"] as? Int ?? 5, 1))
    }

    /// `POST /oauth/v3/token`, asking whether the person has agreed yet.
    public static func deviceTokenRequest(appID: String, appSecret: String, deviceCode: String) -> URLRequest {
        form(accountsURL.appendingPathComponent("oauth/v3/token"),
             ["grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": deviceCode,
              "client_id": appID, "client_secret": appSecret])
    }

    /// `POST /oauth/v3/token`, a new access token for the refresh token, which changes too.
    public static func refreshRequest(appID: String, appSecret: String, refreshToken: String) -> URLRequest {
        var request = URLRequest(url: accountsURL.appendingPathComponent("oauth/v3/token"))
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": appID, "client_secret": appSecret,
        ])
        request.timeoutInterval = 15
        return request
    }

    /// `asked` is the scope the grant was asked with, kept when the reply does not say.
    public static func parseToken(_ data: Data, status: Int, asked: String? = nil, now: Date = Date()) -> TokenReply {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let error = object["error"] as? String ?? ""
        if error.isEmpty, let token = object["access_token"] as? String, !token.isEmpty {
            let expiresIn = object["expires_in"] as? Int ?? 7200
            let refresh = object["refresh_token"] as? String ?? ""
            let refreshIn = refresh.isEmpty ? expiresIn : object["refresh_token_expires_in"] as? Int ?? 604_800
            return .granted(Grant(accessToken: token, expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
                                  refreshToken: refresh, refreshExpiresAt: now.addingTimeInterval(TimeInterval(refreshIn)),
                                  grantedAt: now,
                                  scope: (object["scope"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? asked))
        }
        if error.isEmpty && (status >= 500 || status == 429 || object.isEmpty) {
            return .unavailable(describe(object, fallback: "HTTP \(status)"))
        }
        switch error {
        case "authorization_pending": return .pending(slowDown: false)
        case "slow_down": return .pending(slowDown: true)
        case "access_denied": return .failed("对方拒绝了授权")
        case "expired_token": return .failed("授权链接过期了")
        default: return .failed(describe(object, fallback: "HTTP \(status)"))
        }
    }

    /// `GET /open-apis/authen/v1/user_info`: whose token this is.
    public static func userInfoRequest(token: String) -> URLRequest {
        FeishuAPI.request("GET", "open-apis/authen/v1/user_info", token: token)
    }

    public static func parseOpenID(_ data: Data, status: Int) throws -> String {
        let id = try FeishuAPI.parseReply(data, status: status)["open_id"] as? String ?? ""
        guard !id.isEmpty else { throw FeishuAPI.Failure(code: -1, message: "飞书没有返回授权人的 open_id", retryable: false) }
        return id
    }

    private static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // `+` would read as a space in a form body.
        request.httpBody = Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        request.timeoutInterval = 15
        return request
    }

    private static func describe(_ object: [String: Any], fallback: String) -> String {
        [object["error_description"], object["error"], object["msg"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? fallback
    }
}

/// The cards a person gets in a direct chat about letting the bot act as them.
public enum UserGrantCards {
    /// What the grant is asked for this time.
    public enum Purpose: Sendable {
        /// A document not shared with the bot.
        case documents
        /// Their own calendar.
        case calendar

        var title: String {
            switch self {
            case .documents: "授权读文档"
            case .calendar: "授权看日程"
            }
        }

        var reason: String {
            switch self {
            case .documents: "你刚才让我读的文档没有分享给机器人。授权后，我会用**你自己的身份**读文档：你能看的我才读得到，只在你提问时用。"
            case .calendar: "查会议要看你自己的飞书日历。授权后，我会用**你自己的身份**读你的日程，只在你问起或发早报时用，别人查不到你的日程。"
            }
        }
    }

    /// `scope` is what the link asks for, as `FeishuUserAuth.scope` wrote it.
    public static func request(url: String, minutes: Int, purpose: Purpose, scope: String) -> FeishuCard {
        let asked = Set(scope.split(separator: " ").map(String.init))
        let what = [(FeishuUserAuth.documentScopes, "查看文档和知识库"), (FeishuUserAuth.calendarScopes, "查看日历")]
            .filter { !$0.0.isDisjoint(with: asked) }.map(\.1).joined(separator: "、")
        return FeishuCard(title: purpose.title, tone: .blue, blocks: [
            purpose.reason,
            "[点这里在飞书里授权](\(url))，\(minutes) 分钟内有效。授权好了回到原来的聊天再问一次。",
        ], note: "只申请\(what)的权限，不能改。想撤销，找管理员在设置里移除授权。")
    }

    public static let granted = FeishuCard(title: "已授权", tone: .green,
                                          blocks: ["回到原来的聊天再问一次就行。"])

    public static func failed(_ reason: String) -> FeishuCard {
        FeishuCard(title: "没有授权成功", tone: .grey, blocks: ["\(reason)。需要时再问我一次，我会重新发授权链接。"])
    }
}
