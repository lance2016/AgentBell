import Foundation

/// Someone not on the list clicked 申请开通 and waits for an admin.
public struct AccessRequest: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let openID: String
    /// Feishu's name when the contact directory gave it; empty until then.
    public var name: String
    /// The card they clicked: the answer goes under it, in their chat.
    public let replyTo: String
    public let requestedAt: Date
    /// Why Feishu gave no name, such as a missing contact permission.
    public var nameProblem: String?

    public init(id: UUID = UUID(), openID: String, name: String, replyTo: String, requestedAt: Date = Date()) {
        self.id = id
        self.openID = openID
        self.name = name
        self.replyTo = replyTo
        self.requestedAt = requestedAt
    }

    /// The name, or the end of the open_id while there is none.
    public var displayName: String { name.isEmpty ? "…\(openID.suffix(6))" : name }
}

/// What a button on an access card asks for. Anything else in a value is ignored.
public enum AccessAction: Equatable, Sendable {
    /// 申请开通 on the card a stranger gets.
    case apply
    /// An admin picked a role for a request.
    case grant(UUID, RemoteRole)
    /// An admin turned a request down.
    case deny(UUID)

    var value: [String: String] {
        switch self {
        case .apply: ["action": "apply"]
        case .grant(let id, let role): ["action": "grant", "request": id.uuidString, "role": role.rawValue]
        case .deny(let id): ["action": "deny", "request": id.uuidString]
        }
    }

    public static func parse(_ value: [String: String]) -> AccessAction? {
        switch value["action"] {
        case "apply":
            return .apply
        case "grant":
            guard let id = value["request"].flatMap(UUID.init(uuidString:)),
                  let role = value["role"].flatMap(RemoteRole.init(rawValue:)) else { return nil }
            return .grant(id, role)
        case "deny":
            return value["request"].flatMap(UUID.init(uuidString:)).map(AccessAction.deny)
        default:
            return nil
        }
    }
}

/// The cards of asking for access and answering it.
public enum AccessCards {
    /// To someone not on the list, once a day.
    public static func stranger(appName: String) -> FeishuCard {
        FeishuCard(title: "还没有开通", tone: .grey,
                   blocks: ["你还没有使用这个机器人的权限。点「申请开通」，管理员在飞书或\(appName)里同意后，再发一次就行。"],
                   buttons: [.init("申请开通", style: .primary, value: AccessAction.apply.value)])
    }

    /// In place of the stranger card once they clicked.
    public static let applied = FeishuCard(title: "已申请开通", tone: .blue,
                                           blocks: ["管理员处理后，会在这张卡片下面回复你。"])

    /// To each admin, in a direct chat.
    public static func approval(_ request: AccessRequest) -> FeishuCard {
        let time = request.requestedAt.formatted(date: .abbreviated, time: .shortened)
        let roles = RemoteRole.allCases.map { role in
            "**\(role.title)**：\(RemoteCapability.summary(role.capabilities))"
        }.joined(separator: "\n")
        return FeishuCard(title: "有人申请开通", tone: .orange,
                          blocks: ["\(Self.person(request)) 想用机器人，\(time) 申请。点一个角色就开通，以后可以在设置里调整。",
                                   roles],
                          note: (request.name.isEmpty ? "" : "\(request.name) · ") + "open_id \(request.openID)",
                          buttons: RemoteRole.allCases.map {
                              .init($0.title, style: $0 == .tester ? .primary : .default, value: AccessAction.grant(request.id, $0).value)
                          } + [.init("拒绝", style: .danger, value: AccessAction.deny(request.id).value)])
    }

    /// The applicant's avatar and name, drawn by Feishu from the open_id, so it shows even
    /// when this Mac could not look the name up.
    static func person(_ request: AccessRequest) -> String {
        "<person id='\(request.openID)' show_name=true show_avatar=true style='normal'></person>"
    }

    /// In place of an approval card once someone answered it. `role` nil means refused.
    public static func decided(_ request: AccessRequest, role: RemoteRole?, by admin: String) -> FeishuCard {
        let what = role.map { "已开通「\($0.title)」" } ?? "已拒绝"
        return FeishuCard(title: "\(request.displayName) \(what)", tone: role == nil ? .grey : .green,
                          blocks: ["由 \(RemoteReport.escape(admin)) 处理。"])
    }

    /// An approval card whose request is gone: answered elsewhere, or the list was cleared.
    public static let alreadyDecided = FeishuCard(title: "这个申请已经处理过", tone: .grey,
                                                  blocks: ["在设置 › 飞书机器人 › 成员和权限里能看到结果。"])

    /// To the applicant, under the card they clicked.
    public static func granted(_ role: RemoteRole) -> FeishuCard {
        FeishuCard(title: "已开通", tone: .green,
                   blocks: ["管理员给你开通了「\(role.title)」。现在可以：", RemoteReport.helpText(for: role.capabilities)])
    }

    public static let refused = FeishuCard(title: "申请没有通过", tone: .grey,
                                           blocks: ["管理员没有同意这次申请。有需要可以直接找管理员。"])
}
