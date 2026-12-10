import Foundation

/// A Feishu document read for the small-talk model: the link it was given, Feishu's
/// replies, and the text it gets back. Only new-style documents (docx) can be read, opened
/// directly or through a wiki page. The bot reads as the app, so a document has to be
/// shared with it first.
public enum FeishuDocument {
    /// Longest text the model gets of one document.
    public static let textLimit = 30_000

    /// What a link points at, by its token.
    public enum Link: Equatable, Sendable {
        case docx(String)
        case wiki(String)
    }

    /// A document that was read: what a requirement drafted from it records as its source.
    public struct Info: Equatable, Sendable {
        public let id: String
        public let title: String
        public let url: String
        public let revision: Int?

        public init(id: String, title: String, url: String, revision: Int?) {
            self.id = id
            self.title = title
            self.url = url
            self.revision = revision
        }
    }

    /// The model's arguments, `{"url": "…"}`, as a link and the url itself. A failure's
    /// message goes back to the model.
    public static func link(arguments: String) throws -> (link: Link, url: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] else {
            throw ChatFailure("参数不是 JSON 对象")
        }
        let url = (object["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw ChatFailure("缺少 url：要飞书文档的链接") }
        return (try link(url), url)
    }

    /// `https://…feishu.cn/docx/<token>` or `/wiki/<token>`, also on larksuite.com.
    public static func link(_ url: String) throws -> Link {
        guard let components = URLComponents(string: url), let host = components.host?.lowercased(),
              ["feishu.cn", "larksuite.com"].contains(where: { host == $0 || host.hasSuffix(".\($0)") }) else {
            throw ChatFailure("不是飞书文档链接")
        }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { throw ChatFailure("链接里没有文档") }
        let token = parts[1]
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw ChatFailure("链接里的文档 token 看不懂")
        }
        switch parts[0] {
        case "docx": return .docx(token)
        case "wiki": return .wiki(token)
        case "docs", "doc": throw ChatFailure("这是旧版飞书文档，读不了，请转成新版文档")
        default: throw ChatFailure("只能读飞书文档（docx），不能读表格、多维表格和其他文件")
        }
    }

    /// The document links written in `text`, in order: what the asker themself pointed at.
    public static func links(in text: String?) -> [Link] {
        candidates(in: text).compactMap { try? link($0) }
    }

    /// The document links written in `text` as URLs, each once, in order.
    public static func documentURLs(in text: String?) -> [String] {
        var seen: Set<String> = []
        return candidates(in: text).filter { (try? link($0)) != nil && seen.insert($0).inserted }
    }

    /// Every URL in `text`, cut after its second path part: a URL run into Chinese
    /// punctuation still reads, and a query or anchor is left off.
    private static func candidates(in text: String?) -> [String] {
        guard let text, let pattern = try? NSRegularExpression(pattern: "https?://[A-Za-z0-9.-]+/[A-Za-z]+/[A-Za-z0-9]+")
        else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    /// What the model reads: the title, then the text, cut at `textLimit`.
    public static func text(_ info: Info, content: String) -> String {
        let body = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return "文档《\(info.title)》是空的。" }
        let cut = body.count > textLimit
        return "文档《\(info.title)》的正文" + (cut ? "，太长了，只有前 \(textLimit) 字" : "") + "：\n"
            + (cut ? String(body.prefix(textLimit)) + "\n……（后面没读）" : body)
    }
}

extension FeishuAPI {
    /// `GET /open-apis/wiki/v2/spaces/get_node`: what a wiki page holds. Needs
    /// `wiki:wiki:readonly`, and the page shared with the app.
    public static func wikiNodeRequest(token: String, auth: String) -> URLRequest {
        request("GET", "open-apis/wiki/v2/spaces/get_node", query: ["token": token, "obj_type": "wiki"], token: auth)
    }

    /// The document behind a wiki page: its type, token and title.
    public static func parseWikiNode(_ data: Data, status: Int) throws -> (type: String, token: String, title: String) {
        let node = try parseReply(data, status: status)["node"] as? [String: Any] ?? [:]
        guard let token = node["obj_token"] as? String, !token.isEmpty else {
            throw Failure(code: -1, message: "飞书没有返回知识库页面的内容", retryable: false)
        }
        return (node["obj_type"] as? String ?? "", token, node["title"] as? String ?? "")
    }

    /// `GET /open-apis/docx/v1/documents/{id}`: a document's title and revision. Needs
    /// `docx:document:readonly`, and the document shared with the app.
    public static func documentRequest(id: String, token: String) -> URLRequest {
        request("GET", "open-apis/docx/v1/documents/\(id)", token: token)
    }

    public static func parseDocument(_ data: Data, status: Int) throws -> (title: String, revision: Int?) {
        let document = try parseReply(data, status: status)["document"] as? [String: Any] ?? [:]
        return (document["title"] as? String ?? "", document["revision_id"] as? Int)
    }

    /// `GET /open-apis/docx/v1/documents/{id}/raw_content`: a document's plain text.
    public static func documentTextRequest(id: String, token: String) -> URLRequest {
        request("GET", "open-apis/docx/v1/documents/\(id)/raw_content", query: ["lang": "0"], token: token)
    }

    public static func parseDocumentText(_ data: Data, status: Int) throws -> String {
        try parseReply(data, status: status)["content"] as? String ?? ""
    }
}
