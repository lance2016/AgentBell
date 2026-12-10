import BellSupport
import Testing
@testable import BellCore

struct CommandLineToolTests {
    @Test func readsTheCommandEachShellCouldNotFind() {
        #expect(CommandLineTool.missingCommand(in: "zsh:1: command not found: pre-commit") == "pre-commit")
        #expect(CommandLineTool.missingCommand(in: "bash: line 1: pre-commit: command not found") == "pre-commit")
        #expect(CommandLineTool.missingCommand(in: "`pre-commit` not found.  Did you forget to activate your virtualenv?")
                == "pre-commit")
        #expect(CommandLineTool.missingCommand(in: "error: failed to push some refs") == nil)
    }

    @Test func offersTheSetupOfTheToolAFailureIsAbout() {
        #expect(CommandLineTool.needed(by: CommandLineTool.glabMissing(host: "gitlab.example.com")) == .glab)
        #expect(CommandLineTool.needed(by: "无法读取 MR。请检查公司网络和 glab 登录状态") == .glab)
        #expect(CommandLineTool.needed(by: "noise\nzsh:1: command not found: pre-commit") == .preCommit)
        #expect(CommandLineTool.needed(by: "找不到 Git。请安装 Xcode 命令行工具或 Git。") == .git)
        // A command the app does not know how to set up gets no commands.
        #expect(CommandLineTool.needed(by: "zsh:1: command not found: ruff") == nil)
        #expect(CommandLineTool.needed(by: "推送失败。") == nil)
    }

    @Test func anInstalledGlabOnlyNeedsTheLogin() {
        #expect(CommandLineTool.glab.setupCommands(installed: false) == "brew install glab\nglab auth login")
        #expect(CommandLineTool.glab.setupCommands(installed: true) == "glab auth login")
        #expect(CommandLineTool.glabMissing().contains("公司 GitLab"))
        #expect(CommandLineTool.glabMissing(host: "gitlab.example.com").contains("登录 gitlab.example.com"))
    }
}
