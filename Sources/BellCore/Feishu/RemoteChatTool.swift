import Foundation

/// The functions small talk may offer the model. Each sits behind a permission of the
/// person asking: the model only ever gets the tools that person may use.
public enum RemoteChatTool: String, CaseIterable, Sendable {
    /// Messages of the chat the question came from, within a time range the model picks.
    case readMessages = "read_chat_messages"
    /// A Feishu document someone linked to, as plain text.
    case readDocument = "read_feishu_doc"
    /// A requirement draft the asker then confirms, adds to or cancels.
    case createRequirement = "create_requirement"
    /// A question about a project's code, handed to Claude; the answer comes later.
    case askProject = "ask_project"

    public var capability: RemoteCapability {
        switch self {
        case .readMessages: .chatHistory
        case .readDocument: .documents
        case .createRequirement: .requirements
        case .askProject: .projectQuestions
        }
    }

    /// As Settings lists it.
    public var title: String {
        switch self {
        case .readMessages: "读聊天记录"
        case .readDocument: "读飞书文档"
        case .createRequirement: "记需求草稿"
        case .askProject: "问项目"
        }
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
        case .createRequirement: .createRequirementRule
        case .askProject: .askProjectRule
        }
    }

    /// What the asker is told to do instead, when they may not use the tool.
    public var fallbackPrompt: ChatPrompt? {
        switch self {
        case .readMessages, .readDocument, .askProject: nil
        case .createRequirement: .requirementHint
        }
    }

    public var descriptionPrompt: ChatPrompt {
        switch self {
        case .readMessages: .readMessagesDescription
        case .readDocument: .readDocumentDescription
        case .createRequirement: .createRequirementDescription
        case .askProject: .askProjectDescription
        }
    }

    public var parametersPrompt: ChatPrompt {
        switch self {
        case .readMessages: .readMessagesParameters
        case .readDocument: .readDocumentParameters
        case .createRequirement: .createRequirementParameters
        case .askProject: .askProjectParameters
        }
    }

    /// `projects` are the ones `ask_project` may name: code adds them to its description,
    /// since they come from Settings, not from a prompt.
    public func spec(_ prompts: ChatPrompts, projects: [QuestionProject] = []) -> ChatTool {
        var description = prompts.text(descriptionPrompt)
        if self == .askProject { description += "\n" + ProjectQuestion.projectList(projects) }
        return ChatTool(name: rawValue, description: description, parameters: prompts.text(parametersPrompt))
    }
}
