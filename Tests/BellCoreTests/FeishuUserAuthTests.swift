import Foundation
import Testing
@testable import BellCore

struct FeishuUserAuthTests {
    private func body(_ request: URLRequest) -> String {
        String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
    }

    @Test func deviceAuthorizationAsksForDocumentScopesWithBasicAuth() {
        let scope = FeishuUserAuth.scope(needing: FeishuUserAuth.documentScopes, granted: nil)
        let request = FeishuUserAuth.deviceAuthorizationRequest(appID: "cli_test", appSecret: "s+cret", scope: scope)
        #expect(request.url?.absoluteString == "https://accounts.feishu.cn/oauth/v1/device_authorization")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("cli_test:s+cret".utf8).base64EncodedString())
        let form = body(request)
        #expect(form.contains("client_id=cli_test"))
        #expect(form.contains("scope=docx:document:readonly%20offline_access%20wiki:wiki:readonly"))
    }

    @Test func pollingSendsTheDeviceCodeAndEncodesPlus() {
        let form = body(FeishuUserAuth.deviceTokenRequest(appID: "cli_test", appSecret: "a+b", deviceCode: "dc"))
        #expect(form.contains("grant_type=urn:ietf:params:oauth:grant-type:device_code"))
        #expect(form.contains("device_code=dc"))
        #expect(form.contains("client_secret=a%2Bb"))
        let refresh = FeishuUserAuth.refreshRequest(appID: "cli_test", appSecret: "s", refreshToken: "rt")
        #expect(refresh.url?.absoluteString == "https://accounts.feishu.cn/oauth/v3/token")
        let json = (try? JSONSerialization.jsonObject(with: refresh.httpBody ?? Data())) as? [String: String]
        #expect(json == ["grant_type": "refresh_token", "refresh_token": "rt", "client_id": "cli_test", "client_secret": "s"])
    }

    @Test func deviceAuthorizationReplyGivesTheLink() throws {
        let reply = Data(#"{"device_code":"dc","user_code":"ABCD","verification_uri":"https://example.test/verify","verification_uri_complete":"https://example.test/verify?code=ABCD","expires_in":300,"interval":5}"#.utf8)
        let code = try FeishuUserAuth.parseDeviceAuthorization(reply, status: 200)
        #expect(code == FeishuUserAuth.DeviceCode(deviceCode: "dc", url: "https://example.test/verify?code=ABCD", expiresIn: 300, interval: 5))
        let refused = Data(#"{"error":"invalid_client","error_description":"app secret wrong"}"#.utf8)
        #expect(throws: FeishuAPI.Failure.self) { try FeishuUserAuth.parseDeviceAuthorization(refused, status: 400) }
    }

    @Test func tokenRepliesBecomeGrantsOrWaits() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let ok = Data(#"{"access_token":"at","expires_in":7200,"refresh_token":"rt","refresh_token_expires_in":2592000,"token_type":"Bearer"}"#.utf8)
        guard case .granted(let grant) = FeishuUserAuth.parseToken(ok, status: 200, now: now) else {
            Issue.record("expected a grant")
            return
        }
        #expect(grant.accessToken == "at" && grant.refreshToken == "rt")
        #expect(grant.expiresAt == now.addingTimeInterval(7200))
        #expect(grant.refreshExpiresAt == now.addingTimeInterval(2_592_000))
        #expect(grant.isUsable(at: now) && !grant.isUsable(at: now.addingTimeInterval(7000)))
        #expect(grant.canRefresh(at: now.addingTimeInterval(7000)) && !grant.canRefresh(at: now.addingTimeInterval(2_592_000)))
        func reply(_ error: String) -> FeishuUserAuth.TokenReply {
            FeishuUserAuth.parseToken(Data(#"{"error":"\#(error)"}"#.utf8), status: 400)
        }
        #expect(reply("authorization_pending") == .pending(slowDown: false))
        #expect(reply("slow_down") == .pending(slowDown: true))
        #expect(reply("access_denied") == .failed("对方拒绝了授权"))
        #expect(reply("expired_token") == .failed("授权链接过期了"))
        #expect(reply("invalid_grant") == .failed("invalid_grant"))
    }

    /// The server failing for a while is not the person's grant ending: it is kept.
    @Test func aServerThatDoesNotAnswerIsNotARefusal() {
        #expect(FeishuUserAuth.parseToken(Data("<html>bad gateway</html>".utf8), status: 502) == .unavailable("HTTP 502"))
        #expect(FeishuUserAuth.parseToken(Data(#"{"msg":"busy"}"#.utf8), status: 503) == .unavailable("busy"))
        #expect(FeishuUserAuth.parseToken(Data(#"{"msg":"slow down"}"#.utf8), status: 429) == .unavailable("slow down"))
        #expect(FeishuUserAuth.parseToken(Data(), status: 200) == .unavailable("HTTP 200"))
        // An answer that refuses is still a refusal, whatever its status.
        #expect(FeishuUserAuth.parseToken(Data(#"{"code":20037,"error":"invalid_grant"}"#.utf8), status: 500) == .failed("invalid_grant"))
        #expect(FeishuUserAuth.parseToken(Data(#"{"code":20037,"msg":"refresh token expired"}"#.utf8), status: 400)
                == .failed("refresh token expired"))
    }

    @Test func aGrantWithoutRefreshTokenEndsWithTheAccessToken() {
        let now = Date(timeIntervalSince1970: 0)
        let reply = FeishuUserAuth.parseToken(Data(#"{"access_token":"at","expires_in":600}"#.utf8), status: 200, now: now)
        guard case .granted(let grant) = reply else {
            Issue.record("expected a grant")
            return
        }
        #expect(!grant.canRefresh(at: now))
    }

    @Test func userInfoNamesTheOwner() throws {
        let request = FeishuUserAuth.userInfoRequest(token: "ut")
        #expect(request.url?.path == "/open-apis/authen/v1/user_info")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ut")
        let reply = Data(#"{"code":0,"data":{"open_id":"ou_test","name":"测试员"}}"#.utf8)
        #expect(try FeishuUserAuth.parseOpenID(reply, status: 200) == "ou_test")
        #expect(throws: FeishuAPI.Failure.self) { try FeishuUserAuth.parseOpenID(Data(#"{"code":0,"data":{}}"#.utf8), status: 200) }
    }

    @Test func theRequestCardLinksAndSaysWhatIsAsked() {
        let scope = FeishuUserAuth.scope(needing: FeishuUserAuth.documentScopes, granted: nil)
        let card = UserGrantCards.request(url: "https://example.test/verify", minutes: 5, purpose: .documents, scope: scope)
        let text = card.blocks.joined(separator: "\n")
        #expect(text.contains("(https://example.test/verify)"))
        #expect(text.contains("5 分钟"))
        #expect(card.note == "只申请查看文档和知识库的权限，不能改。想撤销，找管理员在设置里移除授权。")
    }

    @Test func aNewGrantKeepsWhatTheOldOneHadAndAddsWhatIsNeeded() {
        let old = FeishuUserAuth.Grant(accessToken: "a", expiresAt: .distantFuture, refreshToken: "r",
                                       refreshExpiresAt: .distantFuture, grantedAt: Date())
        // Grants from before scopes were kept were for documents.
        #expect(old.covers(FeishuUserAuth.documentScopes))
        #expect(!old.covers(FeishuUserAuth.calendarScopes))
        let scope = FeishuUserAuth.scope(needing: FeishuUserAuth.calendarScopes, granted: old)
        #expect(scope == "calendar:calendar:readonly docx:document:readonly offline_access wiki:wiki:readonly")
        #expect(FeishuUserAuth.scope(needing: FeishuUserAuth.calendarScopes, granted: nil) == "calendar:calendar:readonly offline_access")
        let card = UserGrantCards.request(url: "https://example.test", minutes: 4, purpose: .calendar, scope: scope)
        #expect(card.title == "授权看日程")
        #expect(card.note?.hasPrefix("只申请查看文档和知识库、查看日历的权限") == true)
    }

    @Test func theGrantKeepsTheScopeFeishuGaveOrTheOneAsked() {
        let said = Data(#"{"access_token":"at","expires_in":600,"refresh_token":"rt","scope":"calendar:calendar:readonly offline_access"}"#.utf8)
        guard case .granted(let grant) = FeishuUserAuth.parseToken(said, status: 200, asked: "x") else {
            Issue.record("not granted")
            return
        }
        #expect(grant.covers(FeishuUserAuth.calendarScopes))
        #expect(!grant.covers(FeishuUserAuth.documentScopes))
        let silent = Data(#"{"access_token":"at","expires_in":600}"#.utf8)
        guard case .granted(let asked) = FeishuUserAuth.parseToken(silent, status: 200, asked: "calendar:calendar:readonly") else {
            Issue.record("not granted")
            return
        }
        #expect(asked.scope == "calendar:calendar:readonly")
    }
}
