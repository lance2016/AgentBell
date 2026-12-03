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

    @Test func tableWithoutSeparatorHasNoHeader() {
        let table = MarkdownReport.table(["| a | b |", "|y|z|"])
        #expect(!table.header)
        #expect(table.rows == [["a", "b"], ["y", "z"]])
    }
}
