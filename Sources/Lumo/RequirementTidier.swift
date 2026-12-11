import BellCore
import Foundation

/// Turns free text into requirement drafts with the small-talk model. Never loses the text:
/// without a model, or when its answer is unusable, the text goes in as it stood, marked
/// as needing a tidy-up.
@MainActor
enum RequirementTidier {
    struct Result {
        let drafts: [RequirementDraft]
        /// Why the model was not used or failed; nil when it tidied the text.
        let failure: String?
    }

    /// `many` lets one text hold several requirements, as a pasted list or a file does.
    static func tidy(_ text: String, many: Bool, chat: FeishuChat) async -> Result {
        guard chat.isConfigured else { return Result(drafts: [.untidied(text)], failure: "没有配置模型接口") }
        do {
            let answer = try await chat.complete(system: chat.prompts.text(many ? .tidyMany : .tidyOne), question: text)
            guard let drafts = RequirementDraft.parse(modelAnswer: answer) else {
                return Result(drafts: [.untidied(text)], failure: "模型的回答不是需要的格式")
            }
            return Result(drafts: many ? drafts : [drafts[0]], failure: nil)
        } catch {
            return Result(drafts: [.untidied(text)], failure: FeishuChat.describe(error))
        }
    }

    /// The draft with what the person added merged in. Without a usable model, the
    /// addition is appended to 补充.
    static func supplement(_ draft: RequirementDraft, with addition: String, chat: FeishuChat) async -> Result {
        var appended = draft
        appended.body.notes = [draft.body.notes, addition].filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard chat.isConfigured else { return Result(drafts: [appended], failure: "没有配置模型接口") }
        do {
            let question = RequirementDraft.supplementPrompt(current: draft, addition: addition,
                                                             instruction: chat.prompts.text(.tidyMerge))
            let answer = try await chat.complete(system: chat.prompts.text(.tidyOne), question: question)
            guard var merged = RequirementDraft.parse(modelAnswer: answer)?.first else {
                return Result(drafts: [appended], failure: "模型的回答不是需要的格式")
            }
            merged.priority = merged.priority ?? draft.priority
            return Result(drafts: [merged], failure: nil)
        } catch {
            return Result(drafts: [appended], failure: FeishuChat.describe(error))
        }
    }
}
