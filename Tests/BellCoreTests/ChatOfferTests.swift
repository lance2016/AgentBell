import Foundation
import Testing
@testable import BellCore

struct ChatOfferTests {
    let admin = RemoteCapability.effective([], isAdmin: true)
    let member: Set<RemoteCapability> = [.chat, .chatHistory, .requirements]

    private func offer(_ capabilities: Set<RemoteCapability>, _ kind: RemoteMessage.ChatKind = .direct,
                       development: Bool = true, projects: Bool = true) -> ChatOffer {
        ChatOffer.make(capabilities: capabilities, chatKind: kind, developmentOn: development,
                       hasProjects: projects, canDraftRequirements: true)
    }

    @Test func anAdminInADirectChatMayStartDevelopment() {
        let given = offer(admin)
        #expect(given.tools.contains(.startDevelopment))
        #expect(given.hints.isEmpty)
    }

    @Test func anAdminInAGroupIsToldToWriteDirectly() {
        let given = offer(admin, .group)
        #expect(!given.tools.contains(.startDevelopment))
        #expect(given.hints == [.startDevelopmentInGroup])
    }

    @Test(arguments: [(false, true), (true, false), (false, false)])
    func anAdminWithoutTheFeatureIsToldWhereToTurnItOn(development: Bool, projects: Bool) {
        for kind in [RemoteMessage.ChatKind.direct, .group] {
            let given = offer(admin, kind, development: development, projects: projects)
            #expect(!given.tools.contains(.startDevelopment))
            #expect(given.hints == [.startDevelopmentOff])
        }
    }

    @Test func aMemberNeverHearsOfDevelopment() {
        for kind in [RemoteMessage.ChatKind.direct, .group] {
            let given = offer(member, kind)
            #expect(given.tools == [.readMessages, .createRequirement])
            #expect(given.hints.isEmpty)
        }
    }

    @Test func projectQuestionsAndDraftsNeedTheirSetup() {
        let bare = ChatOffer.make(capabilities: admin, chatKind: .direct, developmentOn: true,
                                  hasProjects: false, canDraftRequirements: false)
        #expect(!bare.tools.contains(.askProject))
        #expect(!bare.tools.contains(.createRequirement))
    }

    @Test func hintsGoBetweenTheRulesAndTheToolRules() {
        let prompts = ChatPrompts(name: "小助手", custom: [
            .rules: "规则。", .requirementHint: "提需求找产品。", .startDevelopmentInGroup: "去私聊。", .readMessagesRule: "读记录。",
        ])
        let given = ChatOffer(tools: [.readMessages], hints: [.startDevelopmentInGroup])
        #expect(RemoteChat.rules(prompts, offer: given) == "规则。\n提需求找产品。\n去私聊。\n读记录。")
    }

    @Test func theDevelopmentRuleSpeaksToTheAdmin() {
        let rule = ChatPrompt.startDevelopmentRule.defaultText(name: "小助手")
        #expect(rule.contains("问你的人是管理员"))
        #expect(rule.contains("能做什么"))
    }

    @Test func theRulesNoLongerRefuseEverything() {
        let rules = ChatPrompt.rules.defaultText(name: "小助手")
        #expect(!rules.contains("不能执行任何操作"))
        #expect(rules.contains("工具"))
        #expect(rules.contains("不透露"))
    }

    @Test func everyToolSaysWhoMayUseIt() {
        #expect(RemoteChatTool.startDevelopment.audience.contains("管理员"))
        #expect(!RemoteChatTool.startDevelopment.audience.contains("查看会话"))
        #expect(RemoteChatTool.readMessages.audience.contains("读聊天记录"))
    }
}

struct ChatMemoryOfferTests {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let without = ChatOffer(tools: [.readMessages], hints: [.startDevelopmentOff])
    let with = ChatOffer(tools: [.readMessages, .startDevelopment], hints: [])

    @Test func aChangedOfferStartsTheChatOver() {
        var memory = ChatMemory()
        memory.record(question: "你能干什么", answer: "改不了代码", in: "c", asker: "admin", offer: without, at: start)
        #expect(memory.history(for: "c", asker: "admin", offer: without, at: start).count == 2)
        #expect(memory.history(for: "c", asker: "admin", offer: with, at: start).isEmpty)
        #expect(memory.snapshot(at: start).isEmpty)
    }

    @Test func othersInTheSameGroupKeepTheContext() {
        var memory = ChatMemory()
        let member = ChatOffer(tools: [], hints: [])
        memory.record(question: "q1", answer: "a1", in: "g", asker: "admin", offer: without, at: start)
        memory.record(question: "q2", answer: "a2", in: "g", asker: "member", offer: member, at: start)
        #expect(memory.history(for: "g", asker: "member", offer: member, at: start).count == 4)
        #expect(memory.history(for: "g", asker: "admin", offer: without, at: start).count == 4)
        // Someone new to the chat has nothing to compare with.
        #expect(memory.history(for: "g", asker: "new", offer: with, at: start).count == 4)
    }
}
