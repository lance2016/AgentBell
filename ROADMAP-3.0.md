# AgentBell 3.0 路线图（草案）

> **状态：草案。** 2026-12-01 定下方向，做完调研；2026-12-02 开始开发。第 4 节的风险验证完以后定稿。进度记在第 8 节，每做完一步更新一次。

2.x 解决的是「Claude Code 的会话该切回哪一个，一个功能的开发过程记在哪」。3.0 把同样的能力带给 Codex：不管用哪个工具，都是同一个面板、同一套开发记录。

## 1. 3.0 要达到什么

**定位变化：** 从「Claude Code 的会话面板和开发记录」，变成「本机编程助手的会话面板和开发记录」，先支持 Claude Code 和 Codex 两种。

**做到什么算完成：**

- 终端里开着的 Codex 会话和 Claude Code 会话一样出现在面板里：状态、通知、桌面角色、气泡、跳回终端、恢复、新建都能用。
- Codex 会话可以加入开发任务；「开始处理」「处理评审意见」可以选用 Codex 开会话；小结和周报读得到 Codex 的会话。
- 同事拿到软件，第一次打开按引导走几步就能用，装了哪个工具就连哪个。
- 只用 Claude Code 的人，体验和 2.8 一样，不会多出要处理的东西。

## 2. 已经定下来的前提

- **团队里很多人用 Codex，包括维护者自己。** 这是 3.0 选这条主线的原因。
- **没有付费的 Apple 开发者账号，不做公证。** 软件直接发给同事安装，第一次打开要点「仍要打开」；之后靠应用内更新（GitHub Releases 加 Ed25519 签名），这条路已经通了。
- **评审意见来自代码审查报告**（AgentBell 自己审的，或同事发来的文字和文件），不读 GitLab 上的 MR 评论。
- **2.0 的原则继续成立**，见 `ROADMAP.md` 第 2 节和 `DESIGN.md` 第 1 节。
- **新增一条：两种工具一视同仁。** 面板上不分主次，会话行只用一个小标签标出来源。只装了一种工具的人，界面上看不到另一种的任何痕迹（标签、设置项、引导步骤都不出现）。

## 3. 调研结果

2026-12-01 在维护者本机查的，Codex CLI 版本 0.153.4（Homebrew，`/opt/homebrew/bin/codex`）。

| AgentBell 依赖的能力 | Claude Code 现在怎么做 | Codex 有什么 | 结论 |
|---|---|---|---|
| 钩子 | `~/.claude/settings.json` 的 `hooks` | `~/.codex/hooks.json`（也可以写在 `config.toml` 的 `[hooks]`），`codex features list` 里 `hooks` 是 stable、默认开 | 有 |
| 钩子事件 | `UserPromptSubmit`、`PreToolUse`、`PermissionRequest`、`Notification`、`PostToolUse`、`Stop`、`StopFailure`、`SessionStart`、`SessionEnd` | 每轮：`PreToolUse`、`PermissionRequest`、`PostToolUse`、`PreCompact`、`PostCompact`、`UserPromptSubmit`、`SubagentStop`、`Stop`；会话级：`SessionStart`、`SubagentStart`、`SessionEnd` | 基本对得上，**少了 `StopFailure` 和 `Notification`** |
| 钩子输入 | stdin 一段 JSON | 同样是 stdin JSON，有 `hook_event_name`、`session_id`、`transcript_path`（从 herdr 的钩子脚本看到的） | `agent-bell-hook` 大部分能复用，字段差异要实测 |
| 钩子生效 | 写进设置就生效 | **要用户在 Codex 里用 `/hooks` 审核并信任一次**，不信任不运行 | 首次引导要写这一步 |
| 别人的钩子 | AI Pet、AgentDock 可能同时在 | 本机 `hooks.json` 里已经有 herdr 的 `SessionStart` 钩子 | 和 `settings.json` 一样，只增删自己的条目 |
| 列出会话 | `claude agents --json`（会话在不在、忙不忙、pid、cwd） | **没有对应命令。** `codex agents` 只是一个交互界面，浏览共享 app-server daemon 上的会话，没有 `--json` | **最大的改动**：要靠进程扫描、`SessionStart`／`SessionEnd`、会话记录拼出来 |
| 会话记录 | `~/.claude/projects/<目录>/<id>.jsonl` | `~/.codex/sessions/<年>/<月>/<日>/` 下的 rollout 文件；`~/.codex/session_index.jsonl` 每行有 `id`、`thread_name`（标题）、`updated_at` | 有，要另写解析 |
| 恢复 | `claude --resume <id>` | `codex resume [SESSION_ID] [PROMPT]` | 能直接对上 |
| 带提示开新会话 | `claude "<提示>" --session-id <id> --add-dir <任务文件夹>` | `codex [PROMPT]`；`--help` 里**没找到 `--add-dir` 和预先指定会话 ID 的参数** | 会话 ID 只能等它开起来再认；能不能读任务文件夹要实验 |
| 跳回终端 | 按 pid 找终端设备号，三种终端的脚本 | 同样的做法应该能用 | 能复用。**ChatGPT 桌面应用里的 Codex 会话没有终端**，只能切到那个应用 |
| 后台跑模型 | `claude -p`（审查、周报、小结） | `codex exec`；还有 `codex review` | 3.0 先不换，见第 6、7 节 |
| 其他 | | `config.toml` 里有 `notify`（每轮结束调一个程序，本机已被 Computer Use 占用） | 不用 `notify`，用钩子 |

当时本机的情况：终端里没有在跑的 Codex，进程里只有 ChatGPT 桌面应用自带的 Codex。

资料：[Codex Hooks 文档](https://developers.openai.com/codex/hooks)、[简体中文版](https://developers.openai.com/zh-Hans/docs/hooks)。事件列表是从简体中文版读到的，英文版没有逐条核对。

## 4. 先验证的风险

开发第一天先做这几个小实验，不对就改方案。实验只写临时脚本，不改 AgentBell 的代码。改 `~/.codex/hooks.json` 前先备份，只加自己的条目，做完恢复。

1. **不靠 `agents --json`，能不能可靠判断 Codex 会话开着还是关了、在忙还是空闲。** 做法：写一个临时钩子，把每个事件的 stdin 原样追加到一个日志文件，同时每秒记一次 `ps` 里 codex 进程的 pid、tty、cwd。开两个终端会话，各跑几轮，再直接关掉一个终端标签页。要看清：终端里的 TUI 进程和会话是不是一对一（Codex 有共享的 app-server daemon）；关掉标签页时有没有 `SessionEnd`；会话 ID 和 pid 怎么对上。**这是整个计划风险最大的一条，它决定第 5 节阶段 2 的做法。**
2. **等你确认什么时候算结束。** 触发一次授权，分别批准和拒绝。看批准后有没有 `PostToolUse`，拒绝后有没有任何事件。
3. **出错怎么知道。** 没有 `StopFailure`。制造一次出错（比如断网、额度不足），看 `Stop` 里有没有出错信息，或者 rollout 文件里怎么记。
4. **新开的 Codex 会话能不能读任务文件夹。** 在项目目录开 `codex "请先读 <任务文件夹里的说明>"`，看沙箱放不放行。不行的话，备选是把说明复制进项目目录下一个被 git 忽略的位置。
5. **ChatGPT 桌面应用里的 Codex 会话要不要显示。** 先看它们触不触发 `~/.codex/hooks.json` 里的钩子，会话记录在不在同一个地方，再决定。

## 5. 先做什么，后做什么

| 阶段 | 内容 | 依赖 |
|---|---|---|
| 0 验证 | 第 4 节的五个实验，定稿本文件 | 无 |
| 1 底座 | 会话带上来源，按来源分开实现；顺便拆超大文件 | 0 |
| 2 Codex 会话进面板 | 发现、状态、通知、跳回、恢复、新建 | 1 |
| 3 Codex 进开发记录 | 加入任务、用 Codex 开始处理、小结和周报读 Codex | 2 |
| 4 首次引导 | 一个窗口走完连接和授权，给同事的安装说明 | 2 |
| 5 质量底线 | 冒烟测试、测试版通道、发版前停一周 | 贯穿全程 |

阶段 3 和阶段 4 可以同时做。

### 阶段 1：底座

**做什么**

- `Session` 带上来源：Claude Code 或 Codex。
- 现在直接写死 Claude Code 的地方按来源分开：列会话（`ClaudeCLI`、`AgentRecord`）、连接钩子（`HookSettings`）、读会话记录（`Transcript`、`SessionHistory`）、恢复命令（`Session.resumeCommand`）、开会话（`PanelController.launchClaude`）、关闭会话（`SessionStopper` 的进程名核对）。
- 只加 Claude Code 一种实现，行为不变。
- 拆分超过 800 行的文件：`PanelView.swift`（约 1000 行）、`PanelController.swift`（约 980 行）这一步反正要动；`DesktopIconController.swift`、`SessionDetailView.swift` 看情况。

**验收**

- 现有测试全部通过，界面和行为和 2.8 一样。
- 加 Codex 时只需要新增实现，不用再改 Claude Code 的代码。

### 阶段 2：Codex 会话进面板

**做什么**

- 连接和断开 Codex 钩子：只增删 `~/.codex/hooks.json` 里命令带 `agent-bell-hook` 的条目，别人的（比如 herdr）一个不动。规则和 `DESIGN.md` 3.8 一样：先备份、先写临时文件再改名、保持键顺序。
- 发现会话、判断状态：按阶段 0 实验的结果定。状态机 `SessionTracker` 尽量共用，缺的事件（出错）另补。
- 标题和最近一句话从 `session_index.jsonl` 和 rollout 文件读。
- 跳回终端、恢复（`codex resume <id>`）、「新建会话」里可以选 Codex。
- 会话行和详情用一个小标签标出来源。只装了一种工具时不显示标签。
- 「已关闭」也收 Codex 的会话。

**验收**

- 一个 Claude Code 会话和一个 Codex 会话同时跑，各触发一次授权、一次长回合、一次出错，面板、通知、气泡、桌面角色的表现都对。
- 直接关掉 Codex 所在的终端标签页，它能移进「已关闭」。
- 断开 Codex 钩子后，`hooks.json` 和连接前完全一样。

### 阶段 3：Codex 进开发记录

**做什么**

- Codex 会话可以「加入任务」，任务的工作区能恢复 Codex 会话。
- 「开始处理」「处理评审意见」「带着一段文字开会话」可以选用 Codex 开。会话 ID 不能预先指定，开起来以后再关联到任务和问题。
- 回填解决办法、回填处置能读 Codex 会话的最后回复。
- 小结和周报的素材读得到 Codex 会话的提问和回答。

**验收**

- 一个任务里同时有 Claude Code 和 Codex 的会话，小结、周报都把两边写进去，没有遗漏，也没有重复。
- 用 Codex 走一遍「开始处理」到「回填」。

### 阶段 4：首次引导

**做什么**

- 第一次打开时一个窗口，按顺序走：连接 Claude Code、连接 Codex（说明要在 Codex 里输入 `/hooks` 信任一次，附截图）、允许通知、授权控制终端。没装的工具那一步不出现。
- 之后在「设置 › 通用」里能重新打开引导。
- 给同事的一页安装说明：拿到 dmg 以后怎么装，第一次打开怎么点「仍要打开」，之后怎么在应用里更新。

**验收**

- 一台没装过 AgentBell 的 Mac，只看引导和说明就能装好、连上、收到第一条通知。

### 阶段 5：质量底线（贯穿全程）

- 关键流程的冒烟测试：跳回终端、记问题、开始处理、处理评审意见。
- 测试版更新通道：现在 `ReleaseCheck` 只认 `releases/latest`，加一个开关接收 pre-release，3.0 先发给几个同事试。
- 3.0 发版前停一周不加新功能，只修问题。

## 6. 3.0 不做

- **公证、Developer ID 签名。** 没有付费账号，直接发软件、应用内更新已经够用。
- **读 GitLab 上的 MR 评论。** 评审意见来自审查报告。
- **需求和方案进任务。** 放到 3.1。
- **修完评审意见后自动复审**（只审上一轮以来的新提交，逐条核对上一轮的意见）。放到 3.2。
- **Codex Cloud 的任务。** 只管本机会话。
- **`notify` 配置。** 本机已被别的程序占用，而且钩子够用。

## 7. 待定问题

- **同事里有没有只用 Codex、根本没装 Claude Code 的人？** 代码审查、周报、小结现在都靠后台跑 `claude -p`。如果有这样的人，这些功能对他们完全用不了，「后台工作流也能用 Codex 跑」（`codex exec`、`codex review`）就要放进 3.0，排在阶段 3 后面；如果大家都两个都装了，放到 3.x。**还没有答复，开工前问一下。**

## 8. 进度

**2026-12-01**

- 2.8.0 已发布：https://github.com/lance2016/AgentBell/releases/tag/v2.8.0 （提交 e957db1）。
- README、DESIGN、UI_DESIGN 按 2.8.0 更新完，`ROADMAP.md` 标为 2.0 已完成。这些改动和另一个会话的代码改动一起提交在 b6b82ed（`refactor: simplify session rows and project pins`），**在本地 main 上，还没推送**。
- 3.0 方向确定：同时支持 Codex 和 Claude Code，加首次引导和质量底线。
- Codex 调研完成，结果在第 3 节。
- 本文件单独提交在 b6b82ed 之后，同样**还没推送**。

**2026-12-02 计划**

1. 确认本地 main 上这两个提交要不要推送。
2. 问第 7 节的待定问题。
3. 做第 4 节的实验，先做 1 和 2。
4. 按实验结果修改第 3 到 5 节，去掉「草案」。
5. 开始阶段 1。
