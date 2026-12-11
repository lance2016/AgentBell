import Foundation

/// Someone not on the list filled in the 申请开通 form and waits for an admin. The name is
/// theirs, as typed: nothing is looked up in the contact directory.
public struct AccessRequest: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let openID: String
    /// What they call themselves; Feishu's own card shows who they really are.
    public let name: String
    /// What they asked to use.
    public let capabilities: Set<RemoteCapability>
    /// What they wrote about why, if anything.
    public let reason: String
    /// The card they submitted: the answer goes under it, in their chat.
    public let replyTo: String
    public let requestedAt: Date
    /// The App ID of the bot they asked through: their open_id is that bot's.
    public let bot: String

    public init(id: UUID = UUID(), openID: String, name: String, capabilities: Set<RemoteCapability>,
                reason: String = "", replyTo: String, requestedAt: Date = Date(), bot: String = "") {
        self.bot = bot
        self.id = id
        self.openID = openID
        self.name = name
        self.capabilities = capabilities.intersection(RemoteCapability.grantable)
        self.reason = reason
        self.replyTo = replyTo
        self.requestedAt = requestedAt
    }
}

/// A request once answered, kept for 申请记录.
public struct AccessRecord: Codable, Equatable, Sendable, Identifiable {
    public let request: AccessRequest
    /// What was granted; nil when refused.
    public let granted: Set<RemoteCapability>?
    public let decidedBy: String
    public let decidedAt: Date

    public var id: UUID { request.id }

    public init(request: AccessRequest, granted: Set<RemoteCapability>?, decidedBy: String, decidedAt: Date = Date()) {
        self.request = request
        self.granted = granted
        self.decidedBy = decidedBy
        self.decidedAt = decidedAt
    }
}

/// The 申请开通 form a stranger gets: its fields and its button, by name.
public enum AccessForm {
    public static let submit = "access_apply"
    static let name = "name"
    static let capabilities = "capabilities"
    static let reason = "reason"

    /// What the form sent back, or why it cannot be filed.
    public static func read(_ value: [String: String]) -> Result<(name: String, capabilities: Set<RemoteCapability>, reason: String), Problem> {
        let trim = { (key: String) in (value[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let name = trim(Self.name)
        guard !name.isEmpty else { return .failure(.noName) }
        let wanted = Set(trim(Self.capabilities).split(separator: ",").compactMap {
            RemoteCapability(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }).intersection(RemoteCapability.grantable)
        guard !wanted.isEmpty else { return .failure(.nothingWanted) }
        return .success((String(name.prefix(40)), wanted, String(trim(Self.reason).prefix(200))))
    }

    public enum Problem: Error, Equatable {
        case noName, nothingWanted

        public var toast: String {
            switch self {
            case .noName: "先填你的名字"
            case .nothingWanted: "至少选一个想用的功能"
            }
        }
    }
}

/// What a button about access asks for. Anything else in a value is ignored.
public enum AccessAction: Equatable, Sendable {
    /// An admin agreed: the person gets what they asked for.
    case grant(UUID)
    /// An admin turned a request down.
    case deny(UUID)
    /// Someone on the list was refused a feature and asks for it, from the 没有权限 card.
    case want(RemoteCapability)

    var value: [String: String] {
        switch self {
        case .grant(let id): ["action": "grant", "request": id.uuidString]
        case .deny(let id): ["action": "deny", "request": id.uuidString]
        case .want(let capability): ["action": "want", "capability": capability.rawValue]
        }
    }

    public static func parse(_ value: [String: String]) -> AccessAction? {
        if value["action"] == "want" {
            guard let capability = value["capability"].flatMap(RemoteCapability.init(rawValue:)),
                  RemoteCapability.grantable.contains(capability) else { return nil }
            return .want(capability)
        }
        guard let id = value["request"].flatMap(UUID.init(uuidString:)) else { return nil }
        switch value["action"] {
        case "grant": return .grant(id)
        case "deny": return .deny(id)
        default: return nil
        }
    }
}

/// The cards of asking for access and answering it.
public enum AccessCards {
    /// To someone not on the list, once a day: a form with their name and what they want.
    public static func stranger(appName: String) -> FeishuCard {
        FeishuCard(title: "还没有开通", tone: .grey,
                   blocks: ["你还没有使用这个机器人的权限。填好下面的申请，管理员在飞书或 \(appName) 里同意后就能用。"],
                   form: FeishuCard.Form(fields: [
                       .text(name: AccessForm.name, label: "你的名字", value: "", placeholder: "管理员靠它认出你", required: true),
                       .choices(name: AccessForm.capabilities, label: "想用的功能",
                                options: RemoteCapability.grantable.map { .init(value: $0.rawValue, title: $0.title) },
                                selected: [], required: true),
                       .text(name: AccessForm.reason, label: "说明", value: "", placeholder: "选填，比如要做什么"),
                   ], buttons: [.init(name: AccessForm.submit, text: "申请开通", style: .primary)]))
    }

    /// In place of the form once they submitted it.
    public static let applied = FeishuCard(title: "已申请开通", tone: .blue,
                                           blocks: ["管理员处理后，会在这张卡片下面回复你。"])

    /// To each admin, in a direct chat. Feishu draws the real name and avatar from the
    /// open_id; the typed name sits next to it, so a made-up one shows. `current` is what
    /// someone already on the list has; nil for a stranger.
    public static func approval(_ request: AccessRequest, current: Set<RemoteCapability>? = nil) -> FeishuCard {
        let time = request.requestedAt.formatted(date: .abbreviated, time: .shortened)
        let who = current == nil ? "\(person(request))（自填：\(RemoteReport.escape(request.name))）" : person(request)
        var lines = ["\(who)\(time) 申请开通",
                     "**想用**：\(RemoteCapability.summary(request.capabilities))"]
        if let current {
            lines.append("**已有**：\(current.isEmpty ? "无" : RemoteCapability.summary(current))")
        }
        if !request.reason.isEmpty { lines.append("**说明**：\(RemoteReport.escape(request.reason))") }
        return FeishuCard(title: "有人申请开通", tone: .orange, blocks: [lines.joined(separator: "\n")],
                          note: "同意就开通上面这些功能，以后可以在设置里调整",
                          buttons: [.init("同意", style: .primary, value: AccessAction.grant(request.id).value),
                                    .init("拒绝", style: .danger, value: AccessAction.deny(request.id).value)])
    }

    static func person(_ request: AccessRequest) -> String {
        "<person id='\(request.openID)' show_name=true show_avatar=true style='normal'></person>"
    }

    /// In place of an approval card once someone answered it. `granted` nil means refused.
    public static func decided(_ request: AccessRequest, granted: Set<RemoteCapability>?, by admin: String) -> FeishuCard {
        let what = granted.map { "已开通：\(RemoteCapability.summary($0))" } ?? "已拒绝"
        return FeishuCard(title: "\(request.name) \(granted == nil ? "已拒绝" : "已开通")", tone: granted == nil ? .grey : .green,
                          blocks: ["\(what)。由 \(RemoteReport.escape(admin)) 处理。"])
    }

    /// An approval card whose request is gone: answered elsewhere, or the list was cleared.
    public static let alreadyDecided = FeishuCard(title: "这个申请已经处理过", tone: .grey,
                                                  blocks: ["在设置 › 飞书机器人 › 申请记录里能看到结果。"])

    /// To the applicant, under the card they submitted.
    public static func granted(_ capabilities: Set<RemoteCapability>) -> FeishuCard {
        FeishuCard(title: "已开通", tone: .green,
                   blocks: ["管理员给你开通了。现在可以：", RemoteReport.helpText(for: capabilities)])
    }

    public static let refused = FeishuCard(title: "申请没有通过", tone: .grey,
                                           blocks: ["管理员没有同意这次申请。有需要可以直接找管理员。"])
}
