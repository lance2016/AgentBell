@testable import BellCore
import BellSupport
import Foundation
import Testing

struct ProjectQuestionTests {
    private let robot = QuestionProject(name: "robot", path: "/tmp/robot", note: "语音机器人")
    private let web = QuestionProject(name: "web", path: "/tmp/web")

    @Test func readsTheModelsCall() throws {
        let call = try ProjectQuestion.call(arguments: #"{"project":" robot ","question":"支持断点续传吗？"}"#)
        #expect(call == ProjectQuestion.Call(project: "robot", question: "支持断点续传吗？"))
        #expect(try ProjectQuestion.call(arguments: #"{"question":"为什么"}"#).project == nil)
        #expect(throws: ChatFailure.self) { try ProjectQuestion.call(arguments: #"{"project":"robot","question":"  "}"#) }
        #expect(throws: ChatFailure.self) { try ProjectQuestion.call(arguments: "robot") }
    }

    @Test func withOneProjectAnyNameMeansIt() {
        #expect(ProjectQuestion.project(named: nil, in: [robot]) == robot)
        #expect(ProjectQuestion.project(named: "机器人", in: [robot]) == robot)
        #expect(ProjectQuestion.project(named: "WEB", in: [robot, web]) == web)
        #expect(ProjectQuestion.project(named: "app", in: [robot, web]) == nil)
        #expect(ProjectQuestion.project(named: "robot", in: []) == nil)
        #expect(ProjectQuestion.unknownProject("app", in: [robot, web]).contains("robot（语音机器人）；web"))
    }

    @Test func onlyAskProjectListsTheProjects() {
        let prompts = ChatPrompts(name: "小助手")
        let spec = RemoteChatTool.askProject.spec(prompts, projects: [robot])
        #expect(spec.name == "ask_project")
        #expect(spec.description.hasPrefix(prompts.text(.askProjectDescription)))
        #expect(spec.description.hasSuffix("可以问的项目：robot（语音机器人）"))
        #expect(!RemoteChatTool.readDocument.spec(prompts, projects: [robot]).description.contains("robot"))
        #expect(RemoteChatTool.offered(to: [.chat, .projectQuestions]) == [.askProject])
        #expect(RemoteCapability.grantable.contains(.projectQuestions))
    }

    @Test func claudeGetsThePromptThenTheQuestion() {
        let question = ProjectQuestion.Question(text: "@机器人 这个支持吗", quoted: "产品小王：能不能断点续传？", restated: "是否支持断点续传")
        let input = ProjectQuestion.input(prompt: "先读代码。", project: robot, commit: "abc1234", question: question)
        #expect(input.hasPrefix("先读代码。\n\n项目：robot（语音机器人）\n代码：origin/main 的提交 abc1234"))
        #expect(input.contains("提问人的话：\n@机器人 这个支持吗"))
        #expect(input.contains("提问人引用的消息：\n产品小王：能不能断点续传？"))
        #expect(input.hasSuffix("闲聊模型对问题的理解，仅供参考：\n是否支持断点续传"))
        let bare = ProjectQuestion.input(prompt: "P", project: web, commit: "c", question: .init(text: "问题"))
        #expect(!bare.contains("引用") && !bare.contains("仅供参考"))
    }

    @Test func theCommandTakesTheTextAfterTheWord() {
        #expect(RemoteCommand.parse("问项目 robot 为什么会断线？") == .question("robot 为什么会断线？"))
        #expect(RemoteCommand.parse("问项目：为什么") == .question("为什么"))
        #expect(RemoteCommand.parse("问项目") == .question(""))
        #expect(RemoteCommand.parse("我想问项目的事") == .none)
        #expect(RemoteCommand.question("").capability == .projectQuestions)
    }

    @Test func theAdminDecidesOnTheCard() throws {
        let origin = ProjectQuestion.Origin(asker: "小王", place: "群聊「产品群」", inGroup: true,
                                            question: .init(text: "这个支持吗", quoted: "能不能断点续传？"))
        let answer = ProjectQuestion.Answer(text: "支持。\n\n## 原因\n见 `Upload.swift:42`", commit: "0123456789abcdef")
        let source = ProjectQuestion.source(robot, commit: answer.commit)
        let card = JobCards.review(id: "q1", title: "问项目 · robot", origin: origin.job, answer: answer.text, note: source)
        #expect(card.buttons.map(\.text) == ["发到群里", "不发"])
        #expect(card.buttons.compactMap { JobAction.parse($0.value) } == [.send("q1"), .hold("q1")])
        #expect(card.blocks[0].contains("**小王** 在群聊「产品群」问：") && card.blocks[0].contains("> 引用：能不能断点续传？"))
        #expect(card.note?.contains("Claude Opus 5.5 读 robot 的代码分析（origin/main @ 01234567）") == true)
        let sent = JobCards.review(id: "q1", title: "问项目 · robot", origin: origin.job, answer: answer.text, note: source, decided: true)
        #expect(sent.buttons.isEmpty && sent.note?.hasSuffix("已回复对方") == true)
        let direct = ProjectQuestion.Origin(asker: "小王", place: "私聊", inGroup: false, question: .init(text: "问"))
        #expect(JobCards.review(id: "q2", title: "t", origin: direct.job, answer: "a", note: "n").buttons.first?.text == "回复对方")
        // The asker's card has only the answer and where it came from.
        let reply = JobCards.answer(answer.text, note: source)
        #expect(reply.buttons.isEmpty && reply.blocks.count == 1 && !reply.blocks[0].contains("小王"))
        #expect(JobAction.parse(["action": "menu", "id": "q1", "do": "send"]) == nil)
    }

    @Test func aProjectNeedsANameARepositoryAndABranch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let good = QuestionProject(name: "robot", path: root.path)
        #expect(good.problem(among: []) == nil)
        #expect(good.problem(among: [QuestionProject(name: "Robot", path: "/x")]) != nil)
        #expect(QuestionProject(name: "", path: root.path).problem(among: []) != nil)
        #expect(QuestionProject(name: "my robot", path: root.path).problem(among: []) != nil)
        #expect(QuestionProject(name: "robot", path: root.appendingPathComponent("sub").path).problem(among: []) != nil)
        #expect(QuestionProject(name: "robot", path: root.path, branch: "").problem(among: []) != nil)
    }

    @Test func messageRequestAsksForOneMessage() {
        let request = FeishuAPI.messageRequest("om_abc", token: "t")
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/open-apis/im/v1/messages/om_abc")
    }

    /// Claude reads origin's branch in a checkout of its own, with the fixed model and
    /// read-only tools; the user's commits, edits and worktrees stay as they were, and
    /// nothing is left behind.
    @Test func readsOriginsBranchWithoutTouchingTheUsersCheckout() async throws {
        let gitPath = try #require(CommandLineTool.gitCandidates.first(where: FileManager.default.isExecutableFile(atPath:)))
        let git = URL(fileURLWithPath: gitPath)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let remote = root.appendingPathComponent("remote.git")
        let repo = root.appendingPathComponent("robot")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func command(_ args: [String], in folder: URL? = nil) async throws -> String {
            let output = try await ProcessRunner.run(git, arguments: args, currentDirectory: folder)
            try #require(output.exitCode == 0, "\(output.standardError)")
            return String(decoding: output.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        _ = try await command(["init", "--bare", remote.path])
        _ = try await command(["init", "-b", "main", repo.path])
        for setting in [["user.email", "q@example.test"], ["user.name", "Question Test"], ["commit.gpgsign", "false"]] {
            _ = try await command(["config"] + setting, in: repo)
        }
        let code = repo.appendingPathComponent("upload.txt")
        try Data("resume-marker\n".utf8).write(to: code)
        _ = try await command(["add", "upload.txt"], in: repo)
        _ = try await command(["commit", "-m", "upload"], in: repo)
        let pushed = try await command(["rev-parse", "HEAD"], in: repo)
        _ = try await command(["remote", "add", "origin", remote.path], in: repo)
        _ = try await command(["push", "origin", "main"], in: repo)
        // Not pushed, and not committed: neither is what people are told about.
        try Data("local commit\n".utf8).write(to: code)
        _ = try await command(["commit", "-am", "local only"], in: repo)
        try Data("local edits\n".utf8).write(to: code)
        let worktrees = try await command(["worktree", "list", "--porcelain"], in: repo)

        let claude = root.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        [ "$(git rev-parse HEAD)" = '\(pushed)' ] && [ "$(cat upload.txt)" = resume-marker ] || exit 11
        case " $* " in *" --permission-mode dontAsk "*" --tools Read,Grep,Glob "*" --model claude-opus-5-5 "*) ;; *) exit 12 ;; esac
        input=$(cat)
        printf '%s' "$input" | grep -q '^先读代码。' || exit 13
        printf '%s' "$input" | grep -q '能不能断点续传' || exit 14
        printf '%s' '{"is_error":false,"result":"支持断点续传。","session_id":"s"}'
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)

        let questions = root.appendingPathComponent("questions")
        let answer = try await ProjectQuestion.answer(
            .init(text: "这个支持吗", quoted: "小王：能不能断点续传？"), about: QuestionProject(name: "robot", path: repo.path),
            prompt: "先读代码。", claude: claude, root: questions
        )
        #expect(answer == ProjectQuestion.Answer(text: "支持断点续传。", commit: pushed))
        #expect(try FileManager.default.contentsOfDirectory(atPath: questions.path).isEmpty)
        #expect(try await command(["worktree", "list", "--porcelain"], in: repo) == worktrees)
        #expect(try await command(["for-each-ref", "refs/lumo"], in: repo).isEmpty)
        #expect(try String(contentsOf: code, encoding: .utf8) == "local edits\n")

        // A branch origin does not have fails, and still leaves nothing behind.
        await #expect(throws: UserFacingError.self) {
            try await ProjectQuestion.answer(.init(text: "问"), about: QuestionProject(name: "robot", path: repo.path, branch: "gone"),
                                             prompt: "P", claude: claude, root: questions)
        }
        #expect(try await command(["for-each-ref", "refs/lumo"], in: repo).isEmpty)
    }

    /// A developer's own question: Claude reads the working tree as it is, edits included,
    /// from a folder of its own, with the same read-only tools and model.
    @Test func answersFromTheLocalWorkingTree() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = root.appendingPathComponent("robot")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("local edits\n".utf8).write(to: project.appendingPathComponent("upload.txt"))
        let claude = root.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        [ "$(pwd -P)" != "$(cd '\(project.path)' && pwd -P)" ] || exit 10
        [ "$(cat '\(project.path)/upload.txt')" = 'local edits' ] || exit 11
        case " $* " in *" --permission-mode dontAsk "*" --tools Read,Grep,Glob "*" --model claude-opus-5-5 --add-dir \(project.path) "*) ;; *) exit 12 ;; esac
        input=$(cat)
        printf '%s' "$input" | grep -q '\(project.path)' || exit 13
        printf '%s' "$input" | grep -q '断点续传在哪' || exit 14
        printf '%s' '{"is_error":false,"result":"在 upload.txt。","session_id":"abc"}'
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)

        let questions = root.appendingPathComponent("questions")
        let answer = try await ProjectQuestion.answerLocally("断点续传在哪", project: project, claude: claude, root: questions)
        #expect(answer == "在 upload.txt。")
        #expect(try FileManager.default.contentsOfDirectory(atPath: questions.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path) == ["upload.txt"])
    }

    @Test func theRunsStayOutOfTheSessionList() {
        let roots = [URL(fileURLWithPath: "/data/Questions"), URL(fileURLWithPath: "/data/Intakes")]
        #expect(BackgroundClaude.isUnlisted(cwd: "/data/Questions/ABC/robot", roots: roots))
        #expect(BackgroundClaude.isUnlisted(cwd: "/data/Intakes/ABC", roots: roots))
        #expect(!BackgroundClaude.isUnlisted(cwd: "/data/Questions", roots: roots))
        #expect(!BackgroundClaude.isUnlisted(cwd: "/data/QuestionsOld/ABC", roots: roots))
        #expect(!BackgroundClaude.isUnlisted(cwd: "/work/robot", roots: roots))
    }

    @Test func goingOnCarriesTheQuestionAndTheAnswer() {
        let prompt = ProjectQuestion.followUpPrompt(question: "断点续传在哪", answer: "在 upload.txt。")
        #expect(prompt.hasPrefix("我刚才问过这个项目一个问题"))
        #expect(prompt.contains("问题：\n断点续传在哪"))
        #expect(prompt.hasSuffix("回答：\n在 upload.txt。"))
    }
}
