@testable import BellCore
import Foundation
import Testing

struct DevSessionTests {
    // MARK: Arguments

    @Test func theFirstRoundNamesTheSessionLaterOnesResumeIt() {
        let first = HostedClaude.arguments(session: "s1", resume: false, model: "opus", planMode: true, name: "飞书 · 加按钮")
        #expect(first.starts(with: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                    "--permission-prompt-tool", "stdio"]))
        #expect(first.contains("--session-id") && !first.contains("--resume"))
        #expect(first.suffix(6) == ["--model", "opus", "--permission-mode", "plan", "--name", "飞书 · 加按钮"])
        let later = HostedClaude.arguments(session: "s1", resume: true, model: "", planMode: false, name: "ignored")
        #expect(later.suffix(2) == ["--resume", "s1"])
        #expect(!later.contains("--model") && !later.contains("--name") && !later.contains("--permission-mode"))
    }

    // MARK: Reading

    private func parse(_ json: String) -> HostedClaude.Event? {
        HostedClaude.parse(Data(json.utf8))
    }

    @Test func readsTheLinesItActsOn() {
        #expect(parse(#"{"type":"system","subtype":"init","session_id":"abc"}"#) == .started(sessionID: "abc"))
        #expect(parse(#"{"type":"system","subtype":"hook_started","session_id":"abc"}"#) == nil)
        #expect(parse(#"{"type":"assistant","message":{"content":[{"type":"text","text":"好的"}]}}"#) == .text("好的"))
        #expect(parse(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{}}]}}"#) == .tool("Bash"))
        #expect(parse(#"{"type":"rate_limit_event"}"#) == nil)
        #expect(parse("not json") == nil)
        let result = parse(#"{"type":"result","subtype":"success","is_error":false,"result":" 改好了 ","duration_ms":61500,"total_cost_usd":0.25}"#)
        #expect(result == .result(.init(text: "改好了", isError: false, subtype: "success", duration: 61.5, cost: 0.25)))
    }

    @Test func readsAPermissionRequestWithItsSuggestions() throws {
        let line = #"""
        {"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash",
        "input":{"command":"curl -sI https://example.com","description":"Fetch headers"},"description":"Fetch headers",
        "permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"curl -sI https://example.com"}],
        "behavior":"allow","destination":"localSettings"}],"tool_use_id":"t1"}}
        """#.replacingOccurrences(of: "\n", with: "")
        guard case .request(let request)? = parse(line) else {
            Issue.record("not a request")
            return
        }
        #expect(request.id == "r1" && request.tool == "Bash" && request.kind == .permission)
        #expect(request.detail == "curl -sI https://example.com")
        #expect(request.description == "Fetch headers")
        #expect(request.suggestions != nil)

        let remembered = try object(HostedClaude.allow(request, remember: true))
        let response = try #require(((remembered["response"] as? [String: Any])?["response"]) as? [String: Any])
        #expect(remembered["type"] as? String == "control_response")
        #expect((remembered["response"] as? [String: Any])?["request_id"] as? String == "r1")
        #expect(response["behavior"] as? String == "allow")
        #expect((response["updatedInput"] as? [String: Any])?["command"] as? String == "curl -sI https://example.com")
        #expect((response["updatedPermissions"] as? [[String: Any]])?.first?["type"] as? String == "addRules")
        let once = try object(HostedClaude.allow(request))
        #expect(((once["response"] as? [String: Any])?["response"] as? [String: Any])?["updatedPermissions"] == nil)
    }

    @Test func readsQuestionsAndPlans() throws {
        let question = #"{"type":"control_request","request_id":"r2","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"用哪种颜色？","header":"颜色","options":[{"label":"红","description":"x"},{"label":"蓝"}],"multiSelect":false}]},"requires_user_interaction":true}}"#
        guard case .request(let asked)? = parse(question) else {
            Issue.record("not a request")
            return
        }
        #expect(asked.kind == .questions([.init(text: "用哪种颜色？", header: "颜色", options: ["红", "蓝"])]))
        let answered = try object(HostedClaude.allow(asked, answers: ["用哪种颜色？": "红"]))
        let input = ((answered["response"] as? [String: Any])?["response"] as? [String: Any])?["updatedInput"] as? [String: Any]
        #expect((input?["answers"] as? [String: String]) == ["用哪种颜色？": "红"])
        #expect(input?["questions"] != nil)

        let plan = #"{"type":"control_request","request_id":"r3","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"1. 改 A\n2. 测 B"}}}"#
        guard case .request(let planned)? = parse(plan) else {
            Issue.record("not a request")
            return
        }
        #expect(planned.kind == .plan("1. 改 A\n2. 测 B"))
        let denied = try object(HostedClaude.deny(planned, message: "先别做"))
        let response = (denied["response"] as? [String: Any])?["response"] as? [String: Any]
        #expect(response?["behavior"] as? String == "deny" && response?["message"] as? String == "先别做")
    }

    @Test func fileToolsShowThePathAndTheChange() {
        let line = #"{"type":"control_request","request_id":"r4","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"/repo/a.txt","content":"bye"}}}"#
        guard case .request(let request)? = parse(line) else {
            Issue.record("not a request")
            return
        }
        #expect(request.path == "/repo/a.txt")
        #expect(request.detail == "/repo/a.txt\n\nbye")
    }

    @Test func aUserMessageIsOneLine() throws {
        let data = HostedClaude.userMessage("第一行\n第二行")
        #expect(data.last == 0x0A && data.dropLast().contains(0x0A) == false)
        let message = try object(data)["message"] as? [String: Any]
        #expect(message?["role"] as? String == "user" && message?["content"] as? String == "第一行\n第二行")
    }

    @Test func linesAreCutAtNewlines() {
        let splitter = LineSplitter()
        #expect(splitter.append(Data("{\"a\":1}\n{\"b\"".utf8)) == [Data("{\"a\":1}".utf8)])
        #expect(splitter.append(Data(":2}\n\n".utf8)) == [Data("{\"b\":2}".utf8)])
        #expect(splitter.append(Data("tail".utf8)).isEmpty)
        #expect(splitter.finish() == [Data("tail".utf8)])
        #expect(splitter.finish().isEmpty)
    }

    private func object(_ line: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
    }

    // MARK: Brief

    @Test func readsTheModelsBrief() {
        let brief = DevBrief.parse("```json\n{\"title\":\" 登录页加记住我 \",\"task\":\"1. 加勾选框\",\"branch\":\"Feat/Remember Me!\",\"project\":\"robot\"}\n```")
        #expect(brief == DevBrief(title: "登录页加记住我", task: "1. 加勾选框", branch: "feat/remember-me", project: "robot"))
        #expect(DevBrief.parse(#"{"title":"","task":"x"}"#) == nil)
        #expect(DevBrief.parse(#"{"title":"x"}"#) == nil)
        #expect(DevBrief.parse("没有 JSON") == nil)
        #expect(DevBrief.parse(#"{"title":"x","task":"y","branch":"中文"}"#)?.branch.hasPrefix("feat/feishu-") == true)
        #expect(DevBrief.parse(#"{"title":"x","task":"y","project":""}"#)?.project == nil)
    }

    @Test func withoutAModelTheTextStandsAsItIs() {
        let now = Date(timeIntervalSince1970: 1_796_900_000)
        let brief = DevBrief.untidied("  修一下登录\n点了没反应  ", now: now)
        #expect(brief.title == "修一下登录")
        #expect(brief.task == "修一下登录\n点了没反应")
        #expect(brief.branch == DevBrief.defaultBranch(now: now))
        #expect(DevBrief.untidied(String(repeating: "长", count: 2000)).task.count == DevBrief.taskLimit)
    }

    @Test func branchNamesAreKeptToWhatGitAndPeopleWrite() {
        #expect(DevBrief.branchName("feat/voice-cut") == "feat/voice-cut")
        #expect(DevBrief.branchName(" Fix//Login  Page ") == "fix/login-page")
        #expect(DevBrief.branchName("-/.") == nil)
        #expect(DevBrief.branchName("登录") == nil)
    }

    @Test func aMergeQuestionCarriesTheBriefAndTheAddition() {
        let question = DevBrief(title: "T", task: "做 A", branch: "feat/a").mergeQuestion("还要 B", instruction: "合并。")
        #expect(question.hasPrefix("已有说明：\n{"))
        #expect(question.contains(#""task":"做 A""#) && question.hasSuffix("补充：\n还要 B\n\n合并。"))
    }

    // MARK: Cards and clicks

    @Test func clicksRoundTrip() {
        for action in [DevAction.allow("t1"), .always("t1"), .deny("t1"), .pick("t1", option: 2),
                       .stop(session: "s"), .end(session: "s"), .desk(session: "s")] {
            #expect(DevAction.parse(action.value, name: "") == action)
        }
        #expect(DevAction.parse([:], name: DevAction.startName) == .start)
        #expect(DevAction.parse([:], name: DevAction.answerName) == .answer)
        #expect(DevAction.parse(["action": "question", "op": "allow"], name: "") == nil)
        #expect(DevAction.parse(["action": "dev", "op": "pick", "option": "x"], name: "") == nil)
    }

    @Test func theFormComesBackAsABrief() {
        let form = DevCards.confirmed(["title": " T ", "task": "做 A", "branch": "feat/a", "project": "robot",
                                       "model": "default", "mode": "plan"])
        #expect(form.brief == DevBrief(title: "T", task: "做 A", branch: "feat/a"))
        #expect(form.project == "robot" && form.model == "" && form.mode == .plan)
        #expect(DevCards.confirmed(["model": "opus"]).model == "opus")
        #expect(DevCards.confirmed([:]).mode == .direct)
    }

    @Test func formAnswersGoByQuestion() {
        let questions = [HostedClaude.Question(text: "颜色？", options: ["红", "蓝"]),
                         HostedClaude.Question(text: "平台？", options: ["iOS, iPadOS", "安卓"], multiSelect: true)]
        #expect(DevCards.answers(["q0": "1", "q1": "0,1"], to: questions) == ["颜色？": "蓝", "平台？": "iOS, iPadOS、安卓"])
        #expect(DevCards.answers([:], to: questions) == ["颜色？": "红", "平台？": ""])
        #expect(DevCards.answers(["q0": "9"], to: questions)["颜色？"] == "红")
    }

    private let record = DevSessionRecord(id: "0123456789", title: "加按钮", project: "robot", directory: "/w/robot-a",
                                          branch: "feat/a", model: "", admin: "ou_1", bot: "cli_1", createdAt: Date())

    @Test func aPermissionCardOffersRememberingOnlyWithSuggestions() {
        let plain = HostedClaude.Request(id: "r", tool: "Bash", kind: .permission, input: Data(#"{"command":"ls"}"#.utf8),
                                         suggestions: nil, description: nil)
        #expect(DevCards.permission(plain, token: "t", record: record).buttons.map(\.text) == ["允许", "拒绝"])
        let suggested = HostedClaude.Request(id: "r", tool: "Bash", kind: .permission, input: Data(#"{"command":"ls"}"#.utf8),
                                             suggestions: Data("[{}]".utf8), description: nil)
        #expect(DevCards.permission(suggested, token: "t", record: record).buttons.count == 3)
        let decided = DevCards.permission(suggested, token: "t", record: record, decided: "已允许")
        #expect(decided.buttons.isEmpty && decided.note == "已允许")
        #expect(DevCards.permission(plain, token: "t", record: record).blocks.last?.contains("```\nls\n```") == true)
    }

    @Test func oneQuestionIsButtonsSeveralAreAForm() {
        let one = DevCards.questions([.init(text: "颜色？", options: ["红", "蓝"])], token: "t", record: record)
        #expect(one.buttons.map(\.text) == ["红", "蓝"] && one.form == nil)
        #expect(one.buttons[1].value == DevAction.pick("t", option: 1).value)
        let many = DevCards.questions([.init(text: "颜色？", options: ["红"]), .init(text: "大小？", options: ["大"])],
                                      token: "t", record: record)
        #expect(many.buttons.isEmpty && many.form?.fields.count == 2)
        guard case .choice(_, _, let options, let selected)? = many.form?.fields.first else {
            Issue.record("not a choice")
            return
        }
        #expect(options.map(\.value) == ["0"] && selected == "0")
    }

    @Test func planModeLastsUntilThePlanIsAccepted() {
        var planned = DevSessionRecord(id: "s", title: "", mode: .plan, project: "", directory: "", branch: "", model: "",
                                       admin: "", bot: "", createdAt: Date())
        #expect(planned.plans)
        planned.planApproved = true
        #expect(!planned.plans)
        #expect(!record.plans)
    }

    @Test func codeBlocksCannotBeClosedByTheirContent() {
        #expect(DevCards.code("a```b", limit: 100) == "```\na'''b\n```")
        #expect(DevCards.code("abcdef", limit: 3) == "```\nabc…\n```")
    }

    @Test func aRoundsCardSaysHowLongItTook() {
        let result = HostedClaude.Result(text: "改好了", isError: false, subtype: "success", duration: 75, cost: 0.5)
        #expect(DevCards.stats(result) == "用时 1 分 15 秒 · 花费 $0.50")
        let card = DevCards.roundDone(result, record: record)
        #expect(card.buttons.map(\.text) == ["结束", "回电脑接着做"])
    }

    @Test func recordsKeepTheNewestAndDropEndedOnesFirst() {
        func make(_ id: String, ended: Bool) -> DevSessionRecord {
            var made = DevSessionRecord(id: id, title: id, project: "p", directory: "/d", branch: "b", model: "",
                                        admin: "a", bot: "b", createdAt: Date())
            made.ended = ended
            return made
        }
        let records = [make("1", ended: false), make("2", ended: true), make("3", ended: false)]
        #expect(DevSessionRecord.trimmed(records, limit: 2).map(\.id) == ["1", "3"])
        #expect(DevSessionRecord.trimmed([make("1", ended: false), make("2", ended: false)], limit: 1).map(\.id) == ["1", "2"])
        #expect(make("s", ended: false).resumeCommand == "cd /d && claude --resume s")
        let spaced = DevSessionRecord(id: "s", title: "", project: "", directory: "/my dir/it's", branch: "", model: "",
                                      admin: "", bot: "", createdAt: Date())
        #expect(spaced.resumeCommand == #"cd '/my dir/it'\''s' && claude --resume s"#)
    }

    // MARK: Command and tool

    @Test func developNeedsASpaceOrAColonAfterTheWord() {
        #expect(RemoteCommand.parse("开发 登录页加记住我") == .develop("登录页加记住我"))
        #expect(RemoteCommand.parse("开发：修一下崩溃") == .develop("修一下崩溃"))
        #expect(RemoteCommand.parse("开发") == .none)
        #expect(RemoteCommand.parse("开发那边说接口改了") == .none)
        #expect(RemoteCommand.develop("x").capability == .sessions)
    }

    @Test func onlyAdminsGetTheDevelopmentTool() {
        #expect(!RemoteChatTool.offered(to: [.chat, .projectQuestions]).contains(.startDevelopment))
        #expect(RemoteChatTool.offered(to: RemoteCapability.effective([.chat], isAdmin: true)).contains(.startDevelopment))
        let robot = QuestionProject(name: "robot", path: "/tmp/robot")
        let spec = RemoteChatTool.startDevelopment.spec(ChatPrompts(name: "小助手"), projects: [robot])
        #expect(spec.name == "start_development" && spec.description.hasSuffix("可以问的项目：robot"))
        #expect(ChatPrompt.isJSONObject(ChatPrompts(name: "x").text(.startDevelopmentParameters)))
    }
}

// MARK: - A round with a stand-in for Claude

@MainActor
struct HostedRoundTests {
    /// Asks once, checks the answer allowed it, reports a result and waits for stdin to close.
    private static let script = """
    #!/bin/bash
    read -r first
    case "$first" in *'"content":"hi"'*) ;; *) exit 11 ;; esac
    echo '{"type":"system","subtype":"init","session_id":"s1"}'
    echo '{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"}}}'
    read -r answer
    case "$answer" in *'"behavior":"allow"'*) ;; *) exit 12 ;; esac
    echo '{"type":"result","subtype":"success","is_error":false,"result":"done","duration_ms":1500}'
    read -r rest
    exit 0
    """

    @Test(.timeLimit(.minutes(1))) func answersARequestAndEndsWhenStdinCloses() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = folder.appendingPathComponent("claude")
        try Data(Self.script.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)

        let round = HostedClaude.Round(session: "s1")
        var events: [HostedClaude.Event] = []
        let (ended, finish) = AsyncStream<Int32>.makeStream()
        try round.start(claude: claude, arguments: [], environment: ProcessInfo.processInfo.environment, in: folder,
                        message: "hi",
                        onEvent: { event in
                            events.append(event)
                            if case .request(let request) = event { round.send(HostedClaude.allow(request)) }
                        },
                        onExit: { code, _ in
                            finish.yield(code)
                            finish.finish()
                        })
        var code: Int32?
        for await exit in ended { code = exit }
        #expect(code == 0)
        #expect(events.count == 3)
        #expect(events.first == .started(sessionID: "s1"))
        #expect(events.last == .result(.init(text: "done", isError: false, subtype: "success", duration: 1.5, cost: nil)))
        #expect(!round.isRunning && !round.canAnswer)
    }

    @Test func aRoundStoppedBeforeItStartsNeverRuns() throws {
        let round = HostedClaude.Round(session: "s2")
        round.stop()
        #expect(throws: CancellationError.self) {
            try round.start(claude: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:],
                            in: FileManager.default.temporaryDirectory, message: "hi", onEvent: { _ in }, onExit: { _, _ in })
        }
        #expect(!round.isRunning)
    }
}
