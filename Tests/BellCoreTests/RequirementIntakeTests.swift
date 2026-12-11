@testable import BellCore
import BellSupport
import Foundation
import Testing

struct RequirementIntakeTests {
    @Test func readsADocumentAsTheUserInMarkdown() {
        #expect(RequirementIntake.fetchArguments("https://example.feishu.cn/docx/abc")
            == ["docs", "+fetch", "--doc", "https://example.feishu.cn/docx/abc", "--doc-format", "markdown", "--as", "user"])
    }

    @Test func takesTheTextAndTitleFromLarkCLI() throws {
        let output = Data(##"{"ok":true,"data":{"document":{"content":"# 唤醒词\n\n支持自定义唤醒词。"}}}"##.utf8)
        let document = try RequirementIntake.document(url: "https://x/docx/a", fromFetch: output, standardError: "")
        #expect(document == RequirementIntake.Document(url: "https://x/docx/a", title: "唤醒词",
                                                       text: "# 唤醒词\n\n支持自定义唤醒词。"))
    }

    @Test func saysWhyADocumentCouldNotBeRead() {
        func failure(_ output: String, _ standardError: String = "") -> String? {
            do {
                _ = try RequirementIntake.document(url: "https://x/docx/a", fromFetch: Data(output.utf8), standardError: standardError)
                return nil
            } catch {
                return (error as? UserFacingError)?.message
            }
        }
        #expect(failure(#"{"ok":false,"error":{"message":"document not found"}}"#)
            == "读不了飞书文档 https://x/docx/a：document not found")
        #expect(failure("", "warn\nneed login\n") == "读不了飞书文档 https://x/docx/a：need login")
        // A refusal comes on stderr, as pretty-printed JSON.
        #expect(failure("", "{\n  \"ok\": false,\n  \"error\": {\n    \"message\": \"Invalid document_id\"\n  }\n}\n")
            == "读不了飞书文档 https://x/docx/a：Invalid document_id")
        #expect(failure(#"{"ok":true,"data":{"document":{"content":"  "}}}"#) == "飞书文档 https://x/docx/a 是空的")
    }

    @Test func theTitleLeavesTheLinksOut() {
        #expect(RequirementIntake.provisionalTitle("导出对话记录 https://example.feishu.cn/docx/AbCd1234 给运营看\n第二行")
            == "导出对话记录 给运营看")
        #expect(RequirementIntake.provisionalTitle("https://example.feishu.cn/docx/AbCd1234") == "未命名需求")
    }

    @Test func claudeGetsTheRulesTheWordsThenEachDocument() {
        let long = String(repeating: "长", count: FeishuDocument.textLimit + 10)
        let input = RequirementIntake.input(words: "做自定义唤醒词，见文档", documents: [
            .init(url: "https://x/docx/a", title: "唤醒词", text: long),
        ])
        #expect(input.hasPrefix(RequirementDraft.systemPrompt(many: false)))
        #expect(input.contains("## 我说的\n\n做自定义唤醒词，见文档"))
        #expect(input.contains("## 飞书文档：唤醒词（https://x/docx/a）"))
        #expect(!input.contains(long))
    }

    @Test func claudeAnswersWithOneRequirement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude")
        let answer = #"{\"items\":[{\"title\":\"自定义唤醒词\",\"kind\":\"feature\",\"background\":\"用户想换唤醒词\",\"expectation\":\"\",\"acceptance\":\"\",\"notes\":\"\",\"priority\":null}]}"#
        try Data("""
        #!/bin/sh
        case " $* " in *" --permission-mode dontAsk "*" --tools  "*) ;; *) exit 12 ;; esac
        cat | grep -q '做自定义唤醒词' || exit 13
        printf '%s' '{"is_error":false,"result":"\(answer)","session_id":"s"}'
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)

        let work = root.appendingPathComponent("intakes")
        let draft = try await RequirementIntake.tidy(words: "做自定义唤醒词", documents: [], claude: claude, root: work)
        #expect(draft.title == "自定义唤醒词")
        #expect(draft.kind == .feature)
        #expect(draft.body.background == "用户想换唤醒词")
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func anAnswerWithoutARequirementFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        cat >/dev/null
        printf '%s' '{"is_error":false,"result":"好的","session_id":"s"}'
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)
        await #expect(throws: UserFacingError.self) {
            try await RequirementIntake.tidy(words: "随便", documents: [], claude: claude, root: root.appendingPathComponent("w"))
        }
    }
}
