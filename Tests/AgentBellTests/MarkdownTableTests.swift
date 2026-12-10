import Testing
@testable import AgentBell

struct MarkdownTableTests {
    @Test func weeklyRiskTableBecomesHeaderAndRows() {
        let table = MarkdownReport.table([
            "| 风险 | 应对方案 |",
            "| --- | :---: |",
            "| a. 接口延期 | a. 先用假数据联调 |",
            "| b. 人手不足 |",
        ])
        #expect(table.header)
        #expect(table.rows == [
            ["风险", "应对方案"],
            ["a. 接口延期", "a. 先用假数据联调"],
            ["b. 人手不足"],
        ])
    }

    /// A reply as the conversation tab shows it: a heading, a list and a table, none left as typed.
    @Test func conversationReplyRendersItsBlocks() {
        let blocks = MarkdownReport.parse("""
        下面几项可以先按默认写：
        - **pageSize 上限**：先按每页 500 条。

        ## 二、要你拍板的

        | 问题 | 我建议 |
        |---|---|
        | 什么时候跑 | 每天凌晨 01:30 |
        """)
        #expect(blocks == [
            .text("下面几项可以先按默认写："),
            .listItem(indent: 0, marker: "•", text: "**pageSize 上限**：先按每页 500 条。"),
            .heading(2, "二、要你拍板的"),
            .table(rows: [["问题", "我建议"], ["什么时候跑", "每天凌晨 01:30"]], header: true),
        ])
    }

    @Test func tableWithoutSeparatorHasNoHeader() {
        let table = MarkdownReport.table(["| a | b |", "|y|z|"])
        #expect(!table.header)
        #expect(table.rows == [["a", "b"], ["y", "z"]])
    }

    @Test func rulesAndQuotesAreDrawnNotShownAsTyped() {
        let blocks = MarkdownReport.parse("结论\n\n---\n\n> 先合并\n> 再观察\n下一段\n\n***")
        #expect(blocks == [.text("结论"), .rule, .quote("先合并\n再观察"), .text("下一段"), .rule])
    }

    @Test func listItemsKeepTheirMarkerApartForAHangingIndent() {
        let blocks = MarkdownReport.parse("- 第一条\n  - 子项\n1. 编号\na. 字母\n* 星号")
        #expect(blocks == [
            .listItem(indent: 0, marker: "•", text: "第一条"),
            .listItem(indent: 1, marker: "•", text: "子项"),
            .listItem(indent: 0, marker: "1.", text: "编号"),
            .listItem(indent: 0, marker: "a.", text: "字母"),
            .listItem(indent: 0, marker: "•", text: "星号"),
        ])
    }

    @Test func aTableRuleIsNotAPageRule() {
        let blocks = MarkdownReport.parse("| a | b |\n| --- | --- |\n| 1 | 2 |")
        #expect(blocks == [.table(rows: [["a", "b"], ["1", "2"]], header: true)])
    }

    @MainActor @Test func genericTypesInProseSurvive() {
        #expect(String(MarkdownReport.inline("返回 Result<String> 时").characters) == "返回 Result<String> 时")
    }
}
