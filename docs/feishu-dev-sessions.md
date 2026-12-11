# 飞书里开发

管理员在飞书私聊里说要开发什么，机器人先回一张确认卡片；点「开始开发」后，LUMO 在这台 Mac 上新建一个 worktree，在里面跑 Claude Code。Claude 要你确认、问你问题、出方案、做完一轮或出错，都私聊发卡片；在卡片上点按钮或回复卡片，就是答它。

## 1. 定下来的规则（2026-12-10）

- 只有管理员能用，只在私聊里用。群里说了不接，回一句去私聊。
- 两种发起方式：
  - 发「开发 要做的事」（「开发」后面要有空格或冒号）。
  - 闲聊开着时，管理员在私聊里说要开发什么，模型调 `start_development`。
  - 两种都只回确认卡片，不会直接开工。
- 确认卡片是一个表单，可以改：
  - 标题
  - 要做的事
  - 项目：沿用「问项目」的项目列表
  - 分支名
  - 模型
  - 开始方式：直接做，或先出方案
- 回复确认卡片写补充，模型把补充合并进去，再回一张新卡片。旧卡片作废，只认最新那张。
- 权限和你自己在终端里开会话一样：用你的 `~/.claude/settings.json` 和项目设置，不另加模式。本来会弹出来问你的，改成卡片。
- 卡片里带 Claude 的原文，截断后显示。这和别的会话卡片默认不带内容不同：不带内容就没法答它。
- 设置在「设置 › 飞书机器人 › 飞书里开发」：总开关、默认模型、默认开始方式、同时在跑几个。

## 2. 实验结论（Claude Code 2.1.341）

| 问题 | 结论 |
|---|---|
| 权限请求能不能交给 LUMO | 能。要加 `--permission-prompt-tool stdio`，只有 `--input-format stream-json --output-format stream-json` 不够（不加时直接拒绝）。请求是 `{"type":"control_request","request":{"subtype":"can_use_tool",…}}`，回 `{"type":"control_response","response":{"subtype":"success","request_id":…,"response":{"behavior":"allow","updatedInput":…}}}`。 |
| 拒绝 | `{"behavior":"deny","message":"…"}`，Claude 读到 message 后会换做法或停下。 |
| 以后不再问 | 把请求里的 `permission_suggestions` 原样放进 `updatedPermissions`，Claude 自己写进 `.claude/settings.local.json`，和终端里选「不再问」一样。 |
| AskUserQuestion | 也走 `can_use_tool`，`requires_user_interaction: true`。答案放进 `updatedInput.answers`（问题原文 → 选的选项）。 |
| 多轮 | 同一进程里再发一条 user 消息就接着做，会话 ID 不变。每轮用 `--resume <id>` 另起进程也行。 |
| LUMO 面板能不能看到 | 能。进程在跑时 `claude agents --json` 列出它，等确认时 `status` 是 `waiting`。用户自己的钩子照常触发。 |

## 3. 做法

- **每轮一个进程**：第一轮用 `--session-id <新 UUID>`，之后每轮 `--resume <id>`。一轮的 `result` 到了就关 stdin，进程自己退出。这样轮与轮之间没有常驻进程，LUMO 重启后回复卡片照样能接着做，回电脑用 `claude --resume` 接手时也不会撞上一个还开着的进程。
- 参数：`-p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio`，再加模型。先出方案时，方案被接受之前的每一轮都加 `--permission-mode plan`（回复修改意见也不会直接动手）；Claude 用 `ExitPlanMode` 交方案时也走 `can_use_tool`，卡片上「按方案开始」就是允许它，之后的轮次不再加。
- Claude 还没建好会话（`system init` 没到）就失败的，下一轮不用 `--resume`，而是带着开头的说明和任务重新开始，回复的话作为补充接在后面。
- 进程退出后等 stdout 和 stderr 读完再算这一轮结束；Claude 的子进程占着管道不放时，最多再等 2 秒。往 stdin 写之前关掉 SIGPIPE（`F_SETNOSIGPIPE`），Claude 意外退出时写失败只记日志，不会带崩 LUMO 。
- 不加 `BackgroundClaude.isolationArguments`：仓库是你自己的，项目的 `CLAUDE.md`、设置、钩子和 MCP 都照常加载，和终端里一样。
- worktree 用 `NewWorktree.create`，从 `origin/<项目分支>` 拉出新分支，放在仓库旁边。分支名经 `check-ref-format` 检查；已存在的分支、默认分支和长期分支（`WorkspaceGit.isProtected`）一律不用。
- 新建一个开发任务（进行中），会话一出现在面板里就挂上去。之后在 LUMO 里推送、提 MR 都走原来的流程和保护规则。
- 跑的时候用 `ProcessInfo.beginActivity(.idleSystemSleepDisabled)` 不让 Mac 空闲睡眠；没有在跑的轮次就放开。
- 同一时间最多跑几轮，按设置（默认 2）。正在新建 worktree 的也算；等你回复的会话不算在跑。
- 这些会话由 LUMO 托管，原来的「会话提醒」不再为它们发卡片，免得一件事两张卡。
- 会话记录（ID、项目、目录、分支、模型、任务、管理员、卡片）存在 `feishu.dev.sessions`，最多 30 个；确认卡片和待回答的请求只在内存里，重启后点旧卡片会提示已过期。

## 4. 卡片

| 卡片 | 什么时候 | 操作 |
|---|---|---|
| 确认开发 | 说了要开发 | 表单：开始开发 / 取消；回复卡片补充 |
| 已开始 | 点了开始，worktree 建好 | 停下这一轮 |
| 要你确认 | Claude 要跑命令、改文件 | 允许 / 以后都允许（有建议规则时）/ 拒绝；回复卡片写原因就是拒绝并告诉它 |
| 有问题问你 | AskUserQuestion | 单个问题：每个选项一个按钮；多个问题：表单；回复卡片写答案 |
| 方案 | 先出方案时 ExitPlanMode | 按方案开始 / 先别做；回复卡片写修改意见 |
| 做完一轮 | `result` | 结束 / 回电脑接着做；回复卡片接着说 |
| 出错 | 进程异常退出、`is_error` | 结束；回复卡片重试 |
| 已结束 | 点了结束 | 写明目录、分支和 `claude --resume` 命令 |

- Claude 的回复截断到 2500 字，命令和文件内容截断到 1200 字，方案截断到 4000 字。
- 一轮还在跑时回复卡片，回「还在做」，不排队。
- 回复一张已经过时的提问卡片（那一轮已经结束），回答不会送出，也不会被当成下一句话。
- 一轮停下或结束后，没回答的请求一律作废；再点按钮提示「这一轮已经停了」。请求卡片发不出去时，直接拒绝这个请求并让 Claude 在总结里说明，不让它一直等。
- 普通成员发「开发 …」不算指令，照旧当闲聊。
- 卡片上的按钮只认管理员点，只认这个会话还在等的那一个请求；点过的卡片换成结果。

## 5. 安全

- 这是唯一会把飞书消息当作提示词交给 Claude、并在这台 Mac 上改代码跑命令的功能，所以只给管理员、只在私聊、开工前要点确认，总开关默认关。
- 能做什么由你自己的 Claude Code 权限设置决定，每次越界都要你在卡片上点。
- 日志记谁发起、哪个项目、会话 ID、每个权限请求的工具名和结果，不记对话内容和命令内容。

## 6. 还没做

- 终端里开的会话在飞书里回话（要把钩子改成阻塞的，风险大）。
- 在群里发起、多人协作。
- 在飞书里看完整 diff、提 MR（回电脑在任务里提）。
- 一轮跑着时的进度卡片。
