import Foundation
import Testing
@testable import BellCore

struct FeishuDocumentTests {
    @Test func linksToDocumentsAndWikiPages() throws {
        #expect(try FeishuDocument.link("https://example.feishu.cn/docx/AbCd123") == .docx("AbCd123"))
        #expect(try FeishuDocument.link("https://example.feishu.cn/docx/AbCd123?from=from_copylink#part") == .docx("AbCd123"))
        #expect(try FeishuDocument.link("https://example.larksuite.com/wiki/Wk9xYz") == .wiki("Wk9xYz"))
        #expect(try FeishuDocument.link("https://feishu.cn/wiki/Wk9xYz") == .wiki("Wk9xYz"))
    }

    @Test(arguments: [
        "https://example.com/docx/AbCd123",
        "https://example.feishu.cn.evil.test/docx/AbCd123",
        "https://example.feishu.cn/docx/",
        "https://example.feishu.cn/docx/Ab-c.d",
        "https://example.feishu.cn/sheets/Sh123",
        "https://example.feishu.cn/docs/Old123",
        "not a link",
    ])
    func otherLinksAreRefused(_ url: String) {
        #expect(throws: ChatFailure.self) { try FeishuDocument.link(url) }
    }

    @Test func linksTheAskerWroteAreFoundInTheirText() {
        let text = "帮我看看 https://example.feishu.cn/docx/AbCd123?from=copy 和 wiki https://example.larksuite.com/wiki/Wk9xYz，谢谢"
        #expect(FeishuDocument.links(in: text) == [.docx("AbCd123"), .wiki("Wk9xYz")])
        #expect(FeishuDocument.links(in: "没有链接") == [])
        #expect(FeishuDocument.links(in: "https://example.com/docx/AbCd123") == [])
        #expect(FeishuDocument.links(in: nil) == [])
    }

    @Test func documentURLsAreKeptUpToTheTokenOnce() {
        let text = "看 https://example.feishu.cn/docx/AbCd123?from=copy，还有 https://example.feishu.cn/docx/AbCd123 和 https://example.feishu.cn/sheets/Sh1"
        #expect(FeishuDocument.documentURLs(in: text) == ["https://example.feishu.cn/docx/AbCd123"])
        #expect(FeishuDocument.documentURLs(in: "没有链接") == [])
    }

    @Test func argumentsNeedAURL() throws {
        let read = try FeishuDocument.link(arguments: #"{"url":" https://example.feishu.cn/docx/AbCd123 "}"#)
        #expect(read.link == .docx("AbCd123"))
        #expect(read.url == "https://example.feishu.cn/docx/AbCd123")
        #expect(throws: ChatFailure.self) { try FeishuDocument.link(arguments: "{}") }
        #expect(throws: ChatFailure.self) { try FeishuDocument.link(arguments: "[]") }
    }

    @Test func requestsAskForTheRightThings() throws {
        let node = FeishuAPI.wikiNodeRequest(token: "Wk9xYz", auth: "t")
        #expect(node.url?.path == "/open-apis/wiki/v2/spaces/get_node")
        #expect(node.url?.query?.contains("token=Wk9xYz") == true)
        #expect(node.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(FeishuAPI.documentRequest(id: "Doc1", token: "t").url?.path == "/open-apis/docx/v1/documents/Doc1")
        let text = FeishuAPI.documentTextRequest(id: "Doc1", token: "t")
        #expect(text.url?.path == "/open-apis/docx/v1/documents/Doc1/raw_content")
        #expect(text.httpMethod == "GET")
    }

    @Test func repliesAreRead() throws {
        let node = Data(#"{"code":0,"data":{"node":{"obj_type":"docx","obj_token":"Doc1","title":"需求池"}}}"#.utf8)
        let parsed = try FeishuAPI.parseWikiNode(node, status: 200)
        #expect(parsed.type == "docx" && parsed.token == "Doc1" && parsed.title == "需求池")
        let document = Data(#"{"code":0,"data":{"document":{"document_id":"Doc1","revision_id":42,"title":"需求池"}}}"#.utf8)
        let meta = try FeishuAPI.parseDocument(document, status: 200)
        #expect(meta.title == "需求池" && meta.revision == 42)
        let raw = Data(#"{"code":0,"data":{"content":"需求池\n一、登录页加验证码"}}"#.utf8)
        #expect(try FeishuAPI.parseDocumentText(raw, status: 200) == "需求池\n一、登录页加验证码")
        let refused = Data(#"{"code":1770032,"msg":"forBidden"}"#.utf8)
        #expect(throws: FeishuAPI.Failure.self) { try FeishuAPI.parseDocumentText(refused, status: 403) }
    }

    @Test func theModelGetsTheTitleAndATrimmedText() {
        let info = FeishuDocument.Info(id: "Doc1", title: "需求池", url: "https://example.feishu.cn/docx/Doc1", revision: 3)
        #expect(FeishuDocument.text(info, content: " 登录页加验证码\n") == "文档《需求池》的正文：\n登录页加验证码")
        #expect(FeishuDocument.text(info, content: "  ") == "文档《需求池》是空的。")
        let long = FeishuDocument.text(info, content: String(repeating: "字", count: FeishuDocument.textLimit + 5))
        #expect(long.hasPrefix("文档《需求池》的正文，太长了，只有前 \(FeishuDocument.textLimit) 字："))
        #expect(long.hasSuffix("……（后面没读）"))
    }
}
