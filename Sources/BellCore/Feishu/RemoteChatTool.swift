import Foundation

/// The functions small talk may offer the model. Each sits behind a permission of the
/// person asking: the model only ever gets the tools that person may use.
public enum RemoteChatTool: String, CaseIterable, Sendable {
    /// Messages of the chat the question came from, within a time range the model picks.
    case readMessages = "read_chat_messages"
    /// A Feishu document someone linked to, as plain text.
    case readDocument = "read_feishu_doc"
    /// The asker's own meetings in a range the model picks.
    case readCalendar = "read_my_calendar"
    /// A requirement draft the asker then confirms, adds to or cancels.
    case createRequirement = "create_requirement"
    /// A question about a project's code, handed to Claude; the answer comes later.
    case askProject = "ask_project"
    /// What an admin wants built, as a confirmation card; nothing starts until they click.
    case startDevelopment = "start_development"

    public var capability: RemoteCapability {
        switch self {
        case .readMessages: .chatHistory
        case .readDocument: .documents
        case .readCalendar: .calendar
        case .createRequirement: .requirements
        case .askProject: .projectQuestions
        case .startDevelopment: .sessions
        }
    }

    /// As Settings lists it.
    public var title: String {
        switch self {
        case .readMessages: "读聊天记录"
        case .readDocument: "读飞书文档"
        case .readCalendar: "查日程"
        case .createRequirement: "记需求草稿"
        case .askProject: "问项目"
        case .startDevelopment: "发起开发"
        }
    }

    /// Who may use it, as Settings says it. Development is not a permission of its own:
    /// admins have it, in a direct chat, once 飞书里开发 is on.
    public var audience: String {
        switch self {
        case .startDevelopment: "管理员，只在私聊里，要先打开「飞书里开发」"
        default: "有「\(capability.title)」权限的人，管理员都有"
        }
    }

    /// What the model is told instead, for an admin the tool is held back from, by reason.
    public var hintPrompts: [ChatPrompt] {
        self == .startDevelopment ? [.startDevelopmentInGroup, .startDevelopmentOff] : []
    }

    /// The tools of these permissions, in a steady order.
    public static func offered(to capabilities: Set<RemoteCapability>) -> [RemoteChatTool] {
        allCases.filter { capabilities.contains($0.capability) }
    }

    /// When to use it, added to the system prompt with the tool.
    public var rulePrompt: ChatPrompt {
        switch self {
        case .readMessages: .readMessagesRule
        case .readDocument: .readDocumentRule
        case .readCalendar: .readCalendarRule
        case .createRequirement: .createRequirementRule
        case .askProject: .askProjectRule
        case .startDevelopment: .startDevelopmentRule
        }
    }

    /// What the asker is told to do instead, when they may not use the tool.
    public var fallbackPrompt: ChatPrompt? {
        switch self {
        case .readMessages, .readDocument, .readCalendar, .askProject, .startDevelopment: nil
        case .createRequirement: .requirementHint
        }
    }

    public var descriptionPrompt: ChatPrompt {
        switch self {
        case .readMessages: .readMessagesDescription
        case .readDocument: .readDocumentDescription
        case .readCalendar: .readCalendarDescription
        case .createRequirement: .createRequirementDescription
        case .askProject: .askProjectDescription
        case .startDevelopment: .startDevelopmentDescription
        }
    }

    public var parametersPrompt: ChatPrompt {
        switch self {
        case .readMessages: .readMessagesParameters
        case .readDocument: .readDocumentParameters
        case .readCalendar: .readCalendarParameters
        case .createRequirement: .createRequirementParameters
        case .askProject: .askProjectParameters
        case .startDevelopment: .startDevelopmentParameters
        }
    }

    /// `projects` are the ones `ask_project` may name: code adds them to its description,
    /// since they come from Settings, not from a prompt.
    public func spec(_ prompts: ChatPrompts, projects: [QuestionProject] = []) -> ChatTool {
        var description = prompts.text(descriptionPrompt)
        if self == .askProject || self == .startDevelopment { description += "\n" + ProjectQuestion.projectList(projects) }
        return ChatTool(name: rawValue, description: description, parameters: prompts.text(parametersPrompt))
    }
}

/// What small talk gives one asker: the tools they may use here, and for an admin a hint
/// about development when it is held back, so the model says where to start it instead of
/// that it cannot. Members are never told about development.
public struct ChatOffer: Hashable, Sendable {
    public let tools: [RemoteChatTool]
    public let hints: [ChatPrompt]
    /// The owner's own tools this asker may use here.
    public let custom: [CustomTool]

    public init(tools: [RemoteChatTool], hints: [ChatPrompt] = [], custom: [CustomTool] = []) {
        self.tools = tools
        self.hints = hints
        self.custom = custom
    }

    /// Nothing for the model to call.
    public var isEmpty: Bool { tools.isEmpty && custom.isEmpty }

    /// Every function offered, the built-in ones first.
    public func specs(_ prompts: ChatPrompts, projects: [QuestionProject] = []) -> [ChatTool] {
        tools.map { $0.spec(prompts, projects: projects) } + custom.map(\.spec)
    }

    /// `capabilities` are the asker's effective ones; an admin has `.sessions`.
    public static func make(capabilities: Set<RemoteCapability>, chatKind: RemoteMessage.ChatKind, developmentOn: Bool,
                            hasProjects: Bool, canDraftRequirements: Bool, custom: [CustomTool] = []) -> ChatOffer {
        let developmentReady = developmentOn && hasProjects
        let tools = RemoteChatTool.offered(to: capabilities)
            .filter { $0 != .createRequirement || canDraftRequirements }
            .filter { $0 != .askProject || hasProjects }
            .filter { $0 != .startDevelopment || (developmentReady && chatKind == .direct) }
        guard capabilities.contains(RemoteChatTool.startDevelopment.capability), !tools.contains(.startDevelopment) else {
            return ChatOffer(tools: tools, custom: custom)
        }
        return ChatOffer(tools: tools, hints: [developmentReady ? .startDevelopmentInGroup : .startDevelopmentOff], custom: custom)
    }
}
