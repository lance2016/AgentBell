# AgentBell 3.0 路线图（草案）

> **状态：已定稿。** 2026-12-01 定下方向，做完调研和第 4 节的实验，按结果改了第 3 到 5 节。进度记在第 8 节，每做完一步更新一次。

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

2026-12-01 在维护者本机查的，Codex CLI 版本 0.153.4（Homebrew，`/opt/homebrew/bin/codex`）。**当天做实验时 Codex 启动即自动升级到了 0.172.0，进程结构也跟着变了（见第 4 节）。** 下表已按 0.172.0 的实测结果改过。Codex 升级很勤，解析它的文件和钩子输入时要容错，并在代码里记下实测过的版本。

| AgentBell 依赖的能力 | Claude Code 现在怎么做 | Codex 有什么 | 结论 |
|---|---|---|---|
| 钩子 | `~/.claude/settings.json` 的 `hooks` | `~/.codex/hooks.json`（也可以写在 `config.toml` 的 `[hooks]`），`codex features list` 里 `hooks` 是 stable、默认开 | 有 |
| 钩子事件 | `UserPromptSubmit`、`PreToolUse`、`PermissionRequest`、`Notification`、`PostToolUse`、`Stop`、`StopFailure`、`SessionStart`、`SessionEnd` | 每轮：`PreToolUse`、`PermissionRequest`、`PostToolUse`、`PreCompact`、`PostCompact`、`UserPromptSubmit`、`SubagentStop`、`Stop`；会话级：`SessionStart`、`SubagentStart`、`SessionEnd` | 基本对得上，**少了 `StopFailure` 和 `Notification`** |
| 钩子输入 | stdin 一段 JSON | 实测：每个事件都有 `session_id`、`cwd`、`transcript_path`、`model`、`permission_mode`；每轮的事件有 `turn_id`；`UserPromptSubmit` 有 `prompt`；`PermissionRequest` 的 `tool_input.description` 是给人看的授权说明；`Stop` 直接带 `last_assistant_message`；`SessionEnd` 有 `reason` | 比 Claude Code 还方便。**但钩子不一定由会话所在的终端进程启动**，见第 4 节实验 1 |
| 钩子生效 | 写进设置就生效 | **要用户在 Codex 里用 `/hooks` 审核并信任一次**，不信任不运行（实测确认） | 首次引导要写这一步 |
| 别人的钩子 | AI Pet、AgentDock 可能同时在 | 本机 `hooks.json` 里已经有 herdr 的 `SessionStart` 钩子 | 和 `settings.json` 一样，只增删自己的条目 |
| 列出会话 | `claude agents --json`（会话在不在、忙不忙、pid、cwd） | **没有对应命令。** `codex agents` 只是一个交互界面，浏览共享 app-server daemon 上的会话，没有 `--json` | **最大的改动**：要靠进程扫描、`SessionStart`／`SessionEnd`、会话记录拼出来 |
| 会话记录 | `~/.claude/projects/<目录>/<id>.jsonl` | `~/.codex/sessions/<年>/<月>/<日>/rollout-<创建时间>-<id>.jsonl`，打开 Codex 时就建好；第一行 `session_meta` 有 `id`、`cwd`、`originator`（终端是 `codex-tui`，`codex exec` 是 `codex_exec`，桌面应用是 `codex_work_desktop`）、`source`、`cli_version`。**`source` 不可靠**：同样是终端，走共享后台进程时是 `vscode`，TUI 自己跑时是 `cli`；区分来源要看 `originator`。每轮以 `task_complete`（可能带 `error`）或 `turn_aborted` 结束。`~/.codex/state_5.sqlite` 的 `threads` 表也有 cwd、标题、创建时间，但它是 Codex 的内部库，只作备用 | 有，要另写解析。优先读 rollout 文件 |
| 恢复 | `claude --resume <id>` | `codex resume [SESSION_ID] [PROMPT]` | 能直接对上 |
| 带提示开新会话 | `claude "<提示>" --session-id <id> --add-dir <任务文件夹>` | `codex [PROMPT]`，0.172.0 起有 `--add-dir`；**仍然不能预先指定会话 ID** | 会话 ID 只能等它开起来再认。任务文件夹不加参数也能读，要写就加 `--add-dir`（实验 4） |
| 跳回终端 | 按 pid 找终端设备号，三种终端的脚本 | 终端里的 TUI 进程有自己的终端设备，脚本能复用；**难点是先找到会话对应哪个 TUI 进程**（实验 1） | 能复用。**ChatGPT 桌面应用里的 Codex 会话没有终端**，只能切到那个应用 |
| 后台跑模型 | `claude -p`（审查、周报、小结） | `codex exec`；还有 `codex review`。**`codex exec` 也会触发钩子**，rollout 里 `originator` 是 `codex_exec` | 有同事只用 Codex，3.0 要支持（第 7 节）。后台跑的会话不能混进面板 |
| 其他 | | `config.toml` 里有 `notify`（每轮结束调一个程序，本机已被 Computer Use 占用） | 不用 `notify`，用钩子 |

当时本机的情况：终端里没有在跑的 Codex，进程里只有 ChatGPT 桌面应用自带的 Codex。

资料：[Codex Hooks 文档](https://developers.openai.com/codex/hooks)、[简体中文版](https://developers.openai.com/zh-Hans/docs/hooks)。事件列表是从简体中文版读到的，英文版没有逐条核对。

## 4. 风险验证结果

2026-12-01 晚上做的，Codex 0.172.0。做法：临时钩子把 11 个事件的 stdin 和进程链写进日志，同时每秒记一次终端里 codex 进程的 pid、tty、cwd。两个 Ghostty 标签页各开一个会话。`~/.codex/hooks.json` 事先备份，做完已恢复原样，herdr 的条目没动过。

### 实验 1：会话开着还是关了、忙还是闲（风险最大的一条）

**结论：钩子足够判断忙闲，但判断「开着还是关了」和「在哪个终端」只能靠扫进程，不能靠钩子。**

- **Codex 有两种运行方式，钩子由谁启动不一样。**
  - 普通的 `codex`：第一个打开的 TUI 会拉起一个共享的后台进程（app-server daemon，`~/.codex/packages/app-server-daemon/.../codex app-server --managed-daemon`）。之后所有会话的钩子都由它启动。标签页 B 的钩子，进程链里显示的是标签页 A 的终端。启动它的 TUI 退出后，它被 launchd 接管，继续活着。
  - 带 `-c` 覆盖配置启动时（`codex -c approvals_reviewer=user -a untrusted`），TUI 自己跑会话，钩子由 TUI 启动，进程链能找到正确的终端。具体哪些参数会切到这种方式没有查清。
  - **所以钩子也补不上 `agents --json` 给的那个 pid。** AgentBell 现在先从 `claude agents --json` 拿到会话的 pid，再从 pid 往上找终端应用和 tty（`TerminalJumper`）。Codex 没有这个命令，钩子的进程链又可能指向别的终端，只能另找办法认出会话的 TUI 进程。
- **`SessionEnd` 不可靠。** 共享后台模式下，TUI 退出（`/exit`）后**整 60 秒**才收到 `SessionEnd`，`reason` 是 `other`，两次都是这样。TUI 自己跑会话时，直接关掉标签页**收不到** `SessionEnd`。
- **`SessionStart` 来得晚。** 要等第一次提问才触发。会话在打开 Codex 时就建好了（rollout 文件那时就写出来了），所以光开着不提问的会话，钩子看不到。
- **会话和 TUI 进程没有直接的对应关系。** 钩子输入里没有 pid 或 tty；共享后台模式下，Codex 自己的日志库里 TUI 进程的日志也不带会话 ID。能用的线索：TUI 进程的 cwd 等于会话的 cwd；TUI 的启动时间和会话的创建时间只差几秒（实测 1 秒和 9 秒，9 秒那次中间有一次自动升级）；`codex resume <id>` 的命令行里直接有会话 ID。
- AI 审查员（`approvals_reviewer = "auto_review"`）自己开的会话不触发钩子，不会混进面板。

### 实验 2：等你确认什么时候算结束

- 批准：`PreToolUse`、`PermissionRequest`，两秒后 `PostToolUse`，最后 `Stop`。和 Claude Code 一样。
- 拒绝：`PermissionRequest` 之后**没有任何钩子事件**。这一轮直接中止，rollout 里记一条 `turn_aborted`（`reason: interrupted`）。下一次提问才会有新事件。
- 用 `approvals_reviewer = "auto_review"` 的人（维护者自己就是）根本不会收到授权请求，由 AI 审查员代批。

### 实验 3：出错怎么知道

- 用不存在的模型名跑 `codex exec`：有 `SessionStart`、`UserPromptSubmit`，然后直接 `SessionEnd`，**没有 `Stop`**。
- rollout 里这一轮以 `task_complete` 结束，带 `error.message`，`last_agent_message` 是空的。
- 断网、额度不足没有专门试，按同一个思路处理：看 rollout 的 `task_complete.error`。

### 实验 4：新会话能不能读任务文件夹

- 在项目目录跑 Codex，不加参数：任务文件夹（`~/Library/Application Support/AgentBell/...`）**能读，不能写**。
- 加 `--add-dir <任务文件夹>`：能写。和 Claude Code 的用法一样。

### 实验 5：ChatGPT 桌面应用里的会话

- 以前的桌面应用会话记在 `~/.codex/sessions` 和 `threads` 表里，`originator` 是 `codex_work_desktop`。
- 实验时在桌面应用里发了一句话，本机没有留下任何会话记录（rollout、`threads`、`thread_turns` 都没有），可能进了普通聊天或 Codex 云端环境。当时实验钩子已经撤掉，没测到它触不触发钩子。
- 定下：3.0 不显示桌面应用的会话（它们没有终端，跳不回去）。不管触不触发钩子，都按 `originator` 过滤掉，所以不再补测。

## 5. 先做什么，后做什么

| 阶段 | 内容 | 依赖 |
|---|---|---|
| 0 验证 | 第 4 节的实验，定稿本文件（已完成） | 无 |
| 1 底座 | 会话带上来源，按来源分开实现；顺便拆超大文件 | 0 |
| 2 Codex 会话进面板 | 发现、状态、通知、跳回、恢复、新建 | 1 |
| 3 Codex 进开发记录 | 加入任务、用 Codex 开始处理、小结和周报读 Codex | 2 |
| 3b 后台工作流用 Codex | 代码审查、周报、小结可以用 `codex exec` 跑 | 3 |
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
- 发现会话、判断状态，按第 4 节的结果分三路：
  - **开着还是关了，靠扫进程。** 定时找终端里的 Codex TUI 进程（有 tty、不是 app-server、不在 ChatGPT.app 里）。会话绑定的 TUI 进程不在了，就算关闭，不等 `SessionEnd`。
  - **会话对应哪个 TUI 进程，靠匹配。** 新的 rollout 文件出现（或收到钩子）时，在 cwd 相同的 TUI 进程里挑启动时间在会话创建之前、而且最接近的那个。`codex resume <id>` 直接从命令行认。同一个目录同时开了好几个、对不上的时候，会话照样显示，只是「跳回终端」退化成切到终端应用，不猜错。
  - **忙还是闲，靠钩子加 rollout。** `UserPromptSubmit`、`PostToolUse` 算在忙，`PermissionRequest` 算等你确认，`Stop` 算空闲。钩子覆盖不到的两种情况读 rollout 的结尾：`turn_aborted`（拒绝授权、按 Esc 打断）回到空闲，`task_complete` 带 `error` 算出错。状态机 `SessionTracker` 尽量共用。
  - 过滤掉不该进面板的：只收 `originator` 是 `codex-tui` 的会话。`codex_exec`（包括 AgentBell 自己在后台跑的）和桌面应用的都不进面板。
  - 备选（没验证）：直接连 Codex 的 app-server 问它加载了哪些会话。协议还在变，扫进程不够用时再看。
- 标题和最近一句话从 rollout 文件读（`session_index.jsonl` 作备用）。
- 跳回终端、恢复（`codex resume <id>`）、「新建会话」里可以选 Codex。
- 会话行和详情用一个小标签标出来源。只装了一种工具时不显示标签。
- 「已关闭」也收 Codex 的会话。

**验收**

- 一个 Claude Code 会话和一个 Codex 会话同时跑，各触发一次授权（批准、拒绝各一次）、一次长回合、一次出错，面板、通知、气泡、桌面角色的表现都对。
- 直接关掉 Codex 所在的终端标签页，几秒内（不是 60 秒）移进「已关闭」。普通 `codex` 和带 `-c` 启动的两种方式都要试。
- 在两个不同目录各开一个 Codex，「跳回终端」都跳得对。
- 断开 Codex 钩子后，`hooks.json` 和连接前完全一样。

### 阶段 3：Codex 进开发记录

**做什么**

- Codex 会话可以「加入任务」，任务的工作区能恢复 Codex 会话。
- 「开始处理」「处理评审意见」「带着一段文字开会话」可以选用 Codex 开，任务文件夹用 `--add-dir` 传进去。会话 ID 不能预先指定，开起来以后再关联到任务和问题（用阶段 2 的匹配：cwd 加启动时间，AgentBell 自己开的进程 pid 是知道的，更好认）。
- 回填解决办法、回填处置能读 Codex 会话的最后回复。
- 小结和周报的素材读得到 Codex 会话的提问和回答。

**验收**

- 一个任务里同时有 Claude Code 和 Codex 的会话，小结、周报都把两边写进去，没有遗漏，也没有重复。
- 用 Codex 走一遍「开始处理」到「回填」。

### 阶段 3b：后台工作流用 Codex

有同事只用 Codex（第 7 节），代码审查、周报、小结不能只靠 `claude -p`。

**做什么**

- 后台跑模型的地方（`ReviewRunner` 和周报、小结的调用）按来源分开，加一个 `codex exec` 的实现。
- 只装了一种工具就用那一种；两种都装了，在设置里选，默认 Claude Code。
- `codex exec` 跑的会话不进面板（阶段 2 已经按 `originator` 过滤）。

**验收**

- 一台只装了 Codex 的机器上，代码审查、周报、小结都能出结果。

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

- ~~同事里有没有只用 Codex、根本没装 Claude Code 的人？~~ **2026-12-01 答复：有。** 所以「后台工作流也能用 Codex 跑」放进 3.0，作为阶段 3b。

## 8. 进度

**2026-12-01**

- 2.8.0 已发布：https://github.com/lance2016/AgentBell/releases/tag/v2.8.0 （提交 e957db1）。
- README、DESIGN、UI_DESIGN 按 2.8.0 更新完，`ROADMAP.md` 标为 2.0 已完成。这些改动和另一个会话的代码改动一起提交在 b6b82ed（`refactor: simplify session rows and project pins`），**在本地 main 上，还没推送**。
- 3.0 方向确定：同时支持 Codex 和 Claude Code，加首次引导和质量底线。
- Codex 调研完成，结果在第 3 节。
- 本文件单独提交在 b6b82ed 之后，同样**还没推送**。

**2026-12-01 晚上**（原计划 12-02 做的，提前做了）

- b6b82ed 和路线图提交 eea3402 已推送到 origin/main。
- 第 7 节有了答复：有同事只用 Codex，新增阶段 3b。
- 做完第 4 节实验 1 到 4，结果和结论写进第 4 节，第 3、5 节跟着改。最大的变化：Codex 0.172.0 有共享的后台进程，钩子找不到会话所在的终端，`SessionEnd` 晚 60 秒或者不来，所以阶段 2 改成「扫进程判断开关，钩子加 rollout 判断忙闲」。
- 实验用的钩子、采样脚本、测试文件都已清理，`~/.codex/hooks.json` 已恢复原样。

**下一步**

1. 开始阶段 1：先列出所有写死 Claude Code 的地方，定 `Session` 的来源字段和按来源分开的接口。
