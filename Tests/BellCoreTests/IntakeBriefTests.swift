import Foundation
import Testing
@testable import BellCore

struct IntakeBriefTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = URL(fileURLWithPath: "/data/Requirements/R-0015")

    func requirement(_ kind: Requirement.Kind = .feature) -> Requirement {
        Requirement(number: 15, title: "导出报表", kind: kind, status: .accepted, createdAt: now)
    }

    @Test func typedWordsAreTidiedThenThePlanIsTalkedOver() {
        let documents = [IntakeBrief.Document(url: "https://example.feishu.cn/docx/AbCd123", file: "2-feishu-doc.md")]
        let brief = IntakeBrief.render(requirement(), folder: folder, origin: .words("要能导出报表，看这个文档"),
                                       documents: documents)
        #expect(brief.hasPrefix("# 整理需求：导出报表"))
        #expect(brief.contains("## 我说的\n\n要能导出报表，看这个文档"))
        #expect(brief.contains("lark-cli docs +fetch --doc"))
        #expect(brief.contains("https://example.feishu.cn/docx/AbCd123 → `/data/Requirements/R-0015/sources/2-feishu-doc.md`"))
        #expect(brief.contains("改写 `/data/Requirements/R-0015/requirement.md`"))
        #expect(brief.contains("讨论技术方案"))
        #expect(brief.contains("`/data/Requirements/R-0015/plan.md`"))
        #expect(brief.contains("## 拆分"))
        #expect(brief.contains("不要修改 `requirement.json`"))
    }

    @Test func aBugIsLookedIntoInstead() {
        let brief = IntakeBrief.render(requirement(.bug), folder: folder, origin: .words("点导出就闪退"), documents: [])
        #expect(brief.contains("讨论排查结果"))
        #expect(brief.contains("## 修复建议"))
        #expect(!brief.contains("lark-cli"))
    }

    @Test func aConversationIsWrittenUpFromWhatWasSaid() {
        let brief = IntakeBrief.render(requirement(), folder: folder, origin: .conversation, documents: [])
        #expect(brief.contains("根据我们前面的对话"))
        #expect(brief.contains("改写 `/data/Requirements/R-0015/requirement.md`"))
        #expect(!brief.contains("## 我说的"))
    }

    @Test func aJoinedConversationOnlyWritesThePlan() {
        let brief = IntakeBrief.render(requirement(), folder: folder, origin: .joined, documents: [])
        #expect(brief.hasPrefix("# 技术方案：导出报表"))
        #expect(brief.contains("不要修改 `requirement.md` 和 `requirement.json`"))
        #expect(!brief.contains("改写"))
        #expect(brief.contains("`/data/Requirements/R-0015/plan.md`"))
    }

    @Test func aSessionIsASourceOfItsOwn() {
        #expect(RequirementSource.Kind.claudeSession.rawValue == "claude.session")
        #expect(RequirementSource.Kind.claudeSession.title == "Claude 会话")
        #expect(RequirementSource.Kind.known.contains(.claudeSession))
        #expect(RequirementArchive.snapshotName(index: 2, kind: .feishuDoc) == "2-feishu-doc.md")
    }
}
