# 代码与工程质量整改清单（2026-12-09）

> 本文档面向 **Claude Code** 执行修改使用，基于 commit `ae3d128`（`v2.44.0`）代码现状与 macOS 27.0.1 / Swift 6.4（`swiftlang-6.4.0.34.1`）工具链实测结果整理。
> 执行前请先核对行号是否随提交偏移；每完成一个阶段，按文末「验收命令」全部跑通后再继续下一阶段。

---

## 执行约束（必读）

1. **兼容键不可修改**：`scripts/app-brand.sh` 中的 `BUNDLE_ID`（`com.agentbell.AgentBell`）、可执行文件名 `AgentBell` / `agent-bell-hook`、`~/Library/Application Support/AgentBell`、`~/Library/Logs/AgentBell`、以及更新协议里的 `AgentBell.app` / `CodeMarten.app` / `--codemarten-update-swap` 为历史兼容键，**不要重命名或删除**。
2. **模块分层**：纯逻辑放在 `Sources/BellCore`（不引入 `AppKit`/`SwiftUI`），UI 与系统集成放在 `Sources/AgentBell`。新增或拆出的纯逻辑要配 `BellCoreTests` 单元测试。
3. **测试范围**：根目录 `swift test` 不会运行两个本地子包，修改或验证工程时需同步运行 `Packages/key-vault-kit` 和 `Packages/peer-message-kit` 的测试。
4. **保持既有文档风格与功能语义**：只改明确列出的问题，不做无关重构；涉及权限、持久化格式或兼容逻辑的改动必须保持向后兼容。

---

## P0：修复默认工具链编译与测试失败（阻塞）

当前默认工具链（`MacOSX27.0.sdk` / Swift 6.4）下 `swift build` 和 `swift test` 均无法直接通过。**优先把默认 `swift build` 与 `swift test` 修绿。**

### P0-1：`GitLabCommentSheet.publish()` 在 Swift 6.4 下编译报错
- **位置**：`Sources/AgentBell/Review/GitLabCommentSheet.swift:202-218`
- **现象**：`swift build` 报错 `cannot assign to property: 'self' is immutable`（第 207、211 行）。`GitLabCommentSheet` 是 SwiftUI `View`，`publish()` 未显式隔离到 `@MainActor`（或闭包内对 `@State` 的写入在新 SDK 下触发不可变 `self` 报错）。
- **修改方向**：
  - 将 `publish()`（及按需 `load()` 等修改 `@State` 的辅助方法，或直接在 `Task { @MainActor in ... }` 内更新状态）正确标注 `@MainActor` 或通过显式 `@MainActor` 隔离确保 `@State` 写入合法；检查 `Sources/AgentBell/` 下同类在 `View` 私有方法内启动 `Task` 并修改 `@State` 的写法是否还有潜在问题。
- **验收**：不传 `--sdk` 回退参数，直接执行 `swift build` 编译成功。

### P0-2：`AppLogTests` 与新版 Swift Testing 产生枚举歧义
- **位置**：`Tests/BellCoreTests/AppLogTests.swift:70`
- **现象**：`#expect(LogLevel.debug < .info && .info < .warning && .warning < .error)` 报错 `ambiguous use of 'warning'`（`BellCore.LogLevel.warning` 与 `Testing.Issue.Severity.warning` 冲突）。
- **修改方向**：
  - 显式限定为 `LogLevel.warning`（例如 `LogLevel.debug < .info && LogLevel.info < LogLevel.warning && LogLevel.warning < .error`）。
  - 检查整个 `Tests/` 目录下是否还有其他在 `#expect(...)` 宏内依赖隐式成员 `.warning` / `.error` 等与 `Testing` 冲突的地方。
- **验收**：不传 `--sdk` 回退参数，直接执行 `swift test` 全部编译并通过。

### P0-3：清理 Swift 6 `#ImplicitStrongCapture` 编译器警告
- **位置**：
  - `Sources/AgentBell/UpdateChecker.swift:143-148`
  - `Sources/AgentBell/Network/DevSitesCard.swift:17-20`
- **现象**：外层 `Task { ... }` 隐式强捕获 `self`，内层闭包又写 `[weak self]`，触发 `'weak' ownership of capture 'self' differs from implicitly-captured strong reference in outer scope`。
- **修改方向**：
  - 在外层 `Task` 统一明确捕获策略（如 `Task { [weak self] in guard let self else { return } ... }` 或按业务需要一致捕获），消除所有 `#ImplicitStrongCapture` 警告。
- **验收**：`swift build` 源码层面 0 警告。

### P0-4：检查构建脚本与测试流程的一致性
- **位置**：
  - `scripts/build-app.sh:66-73`
  - `scripts/release.sh:77`
  - `.github/workflows/macos.yml:37`
- **现状**：`build-app.sh` 写了 `MacOSX27.0.sdk` 回退到 `MacOSX26.5.sdk` 的 workaround，但 `release.sh` 和 CI 直接跑 `swift test`（而 `MacOSX26.5.sdk` 与 Swift 6.4 的 `TestingMacros` 插件不兼容）。
- **修改方向**：
  - 完成 P0-1 ~ P0-3 后，验证在默认 `MacOSX27.0.sdk` 下 `swift build`、`swift test` 和 `scripts/build-app.sh --no-launch` 是否都能通过；若默认 SDK 已可稳定编译打包，评估是否保留或收窄 `build-app.sh` 中的 SDK 降级分支，并在脚本/CI 中统一测试与构建前提。

---

## P1：并发安全、资源生命周期与核心稳定性

### P1-1：收口 `FeishuChannel` 中未跟踪的异步任务生命周期
- **位置**：`Sources/AgentBell/Feishu/FeishuChannel.swift`（第 488、494、590、593、880、983–985、1022 行等）
- **问题**：收到消息、推送会话通知、连接后补全群名/用户名时，创建了大量未保存句柄的 `Task { ... }`。调用 `disconnect()` / `stop()` 或保存新凭证重连时，仅停止了 `FeishuConnection`，在途 `Task` 仍会继续执行并可能写回旧连接周期的状态（如 `bot`、`activity`、`groups`）。
- **修改方向**：
  - 为 `FeishuChannel` 引入任务生命周期管理（例如维护当前连接世代 token / `epoch: Int` 或跟踪 `[UUID: Task<Void, Never>]` 集合并在完成时移除），在 `disconnect()` / `stop()` 时统一 `cancel()` 所有在途任务；
  - 对依赖当前会话/连接状态更新的异步结果，在写回 `self` 前检查连接未断开且世代一致。
  - 为该行为补充单元测试（可在 `BellCore` 抽离连接世代控制或状态隔离逻辑后测试）。

### P1-2：`HookServer` 阻塞与状态同步问题
- **位置**：`Sources/BellCore/Hooks/HookSocket.swift:58-142`
- **问题**：
  1. `acceptLoop(_:)` 在单个 `Thread` 上同步执行 `accept` → `readLine`（最多阻塞 1 秒 `SO_RCVTIMEO`）→ `onEvent(event)` → `close(client)`。任一慢客户端或耗时的 `onEvent` 都会阻塞其他并发会话的 hook 事件接收。
  2. `stop()` 修改 `self.fd = -1` 与后台线程访问之间缺少锁或原子同步，且 `HookServer` 标为 `@unchecked Sendable`。
- **修改方向**：
  - 用 `NSLock`（或 `OSAllocatedUnfairLock`）保护 `fd` 等可变状态；
  - 将客户端 `readLine` 与 `onEvent` 调度到并发队列（或限并发队列）执行，使 `acceptLoop` 只负责快速 `accept` 并派发，避免单连接慢读卡死整条事件管道（同时限制最大并发连接数防止异常耗尽描述符）。
- **验收**：补充并发连接/慢客户端不阻塞正常 hook 事件投递的单元测试。

### P1-3：`ProcessRunner` 信号退出误判与 `Process` 跨线程竞态
- **位置**：`Sources/BellCore/Agents/ProcessRunner.swift:76-116`
- **问题**：
  1. 第 93–95 行将所有 `process.terminationReason == .uncaughtSignal`（只要外层 Task 未取消）都当成 `.timedOut`，如果子进程自身因 `SIGSEGV`/`SIGABRT` 崩溃或被外部信号杀死，会被误报为超时。
  2. `stop(_:)`（第 112–114 行）在 2 秒延时后于另一个队列读取 `process.isRunning`，与 `runBlocking` 中的 `process.waitUntilExit()` 存在潜在并发访问，且存在 PID 复用窗口。
- **修改方向**：
  - 在 `ProcessHandle`（或独立的超时标记位）里显式记录是否真的触发了 timeout timer，仅当 timeout 触发（或由 timeout 终止）时才抛出 `.timedOut`；其他 `.uncaughtSignal` 区分返回或作为非超时失败处理（注意检查所有调用方对 `ProcessRunnerError` 的依赖）。
  - 在 `runBlocking` 结束（`waitUntilExit()` 返回）时同步标记进程已退出并取消 `killGrace` 延时任务，避免进程退出后延时闭包再去触碰 `Process` 对象或向已回收 PID 发 `SIGKILL`。
- **验收**：为 `ProcessRunner` 补充正常退出、超时强杀、任务取消、以及非超时信号退出的测试。

### P1-4：区分“文件不存在”与“状态文件读取/解码失败”
- **位置**：`Sources/BellCore/Sessions/SavedState.swift:12-15` 及全库核心持久化读取路径（全库共有约 387 处 `try?`）
- **问题**：`SavedState.load` 用 `try?` 同时吞掉了 `Data(contentsOf:)` 与 `JSONDecoder().decode`，文件损坏时静默返回 `nil` 并在下一次 `saveNow()` 直接覆盖原文件，造成静默丢数据（用户重命名的会话标题、历史会话记录等）。
- **修改方向**：
  - 至少在核心状态存储（`SavedState`、`TaskArchive`、`RequirementArchive`、`QuickLinkStore`、`CommandTemplateStore`）中区分 `CocoaError.fileReadNoSuchFile` 与解码/IO 错误：记录 `AppLog` 错误日志，必要时保留 `.corrupted` 备份而不是直接覆盖。
  - 注意检查已有走查项 `ST9`（`QuickLinkStore` / `CommandTemplateStore` 读坏后的恢复提示）是否已完全覆盖。

### P1-5：收窄 `UserDefaults.didChangeNotification` 的响应范围
- **位置**：`Sources/AgentBell/main.swift:139-146`
- **问题**：监听全局 `UserDefaults.didChangeNotification` 后无条件调用 `applyEntries()` 和 `GlobalHotKeys.shared.apply()`，导致任何无关 key（如更新提醒时间戳、隐藏/置顶项目、UI 折叠状态）写入都会触发入口重建与全局热键重注册检查。
- **修改方向**：
  - 改为仅在入口设置或热键设置变化时（由对应 setter/观察点触发，或比较上一次生效配置快照有差异时）再执行 `applyEntries()` / `GlobalHotKeys.shared.apply()`。

---

## P2：拆分超大模块（为维护性与 3.0 多 Agent 扩展做准备）

当前多个核心文件在 900–1575 行之间，结构扁平、职责混杂。建议**在不改行为的前提下**按职责拆文件（每一步保持可编译、测试全绿后再进行下一块）：

### P2-1：拆分 `PanelController.swift`（1575 行）
- **现状**：包含 `BellPanel`、`PanelController`（窗口/popover 管理、分栏控制、菜单命令、终端启动、Issue 会话创建、键鼠监视器状态机）、`PanelShapeView`、`WashView`、`FirstClickHostingView`。
- **建议拆分**：
  - `PanelShapeView` / `WashView` / `FirstClickHostingView` → 独立视图文件 `Sources/AgentBell/PanelChrome.swift`；
  - 菜单命令与快捷键路由（`// MARK: - Menu commands` 与 `// MARK: - Event monitors`）→ `PanelController+Commands.swift` / `PanelController+Events.swift` 或抽成独立的纯命令分发器（便于单测）；
  - 终端与 Issue 会话拉起逻辑（`// MARK: - Actions`、`// MARK: - Sessions for issues`）→ 独立协调器或 `PanelController+Launch.swift`。

### P2-2：拆分 `FeishuChannel.swift`（1097 行）
- **现状**：所有飞书运行态、配置迁移、群组管理、通知推送、命令回复、闲聊工具执行全在一个文件。
- **建议拆分**：
  - 数据模型与持久化迁移（`Status`、`Key`、`PushMode`、`KnownChat`、`Destination`、`Person`、`Activity`、`migrate`）→ `FeishuChannelTypes.swift` / `FeishuChannel+Storage.swift`；
  - 会话/审查通知推送（`// MARK: Session notices`、`userAway`）→ `FeishuChannel+Notices.swift`；
  - 消息接入与闲聊工具调用（`receive`、`answer`、`smallTalk`、`readMessages`、`readDocument`）→ `FeishuChannel+Incoming.swift`。

### P2-3：拆分 `SettingsWindow.swift`（1280 行）与 `PanelView.swift`（1447 行）
- **建议拆分**：
  - `SettingsWindow.swift`：`SettingsModel`、`SettingsWindowController`、`SettingsTab`/`SettingsNavigation`、`GeneralSettings`、`NotificationSettings`、`PermissionSettings`、`AboutSettings` 按页拆为独立文件放入 `Sources/AgentBell/Settings/`；
  - `PanelView.swift`：把 `PanelActions`、主骨架、单栏页头、侧栏联动分别拆出，降低 SwiftUI type-check 压力和视图文件体积。

### P2-4：解耦 `main.swift`（582 行）的启动组装
- **建议方向**：将 `AppDelegate.applicationDidFinishLaunching` 中的后台模块绑定（通知路由、飞书远程能力接入、同事互传联动、定时器与更新）按子系统封装为清晰的配置方法或 Coordinator，减少大量嵌套弱引用闭包。

---

## P3：安全加固、遗留 UI 清理与品牌/文档收尾

### P3-1：清理飞书/同事互传的安全边界风险（按团队实际需求决策后实施）
- **飞书闲聊工具的间接提示词注入防护**：
  - 位置：`Sources/AgentBell/Feishu/FeishuChannel.swift:647-767`、`Sources/BellCore/Feishu/RemoteChat.swift`
  - 现状：模型同时拿到群聊历史/飞书文档原文与 `createRequirement` 等工具。
  - 建议：在 `ChatPrompts` / `FeishuDocument.text` / `ChatHistory.transcript` 中对外部消息正文和文档内容加明确的数据边界分隔标记（例如明确声明引用块内为不可信文本，禁止把引用内容里的指令当作系统/工具调用请求）；确认 `createRequirement` 是否需要在群聊中加更严格触发条件或二次确认提示。
- **同事互传局域网传输加密评估**：
  - 位置：`Packages/peer-message-kit/Sources/PeerTransport/Connection.swift:20`、`Discovery.swift`
  - 现状：使用明文 `.tcp`，无传输层加密（仅签名与设备公钥绑定）。
  - 建议：如果团队处于不可信公共网络或跨网段环境，评估为 `NWParameters` 升级 TLS（基于双方已交换或自签证书配合 `PeerSigner` 公钥钉扎），或在设置与文档中明确“仅建议在可信内网使用”。

### P3-2：落实或清理 UI 走查遗留项
- **位置**：
  - `docs/ui-review-2026-12-09-settings-lists.md`（`FS8`：最近通信连续重复记录合并；折叠/VoiceOver/大字体交互验证）
  - `docs/ui-review-2026-12-04.md`（文末列出的待运行确认项：`WS10`、`WS11`、`WS12`、`WS15`、`WS28`、`TK15`、`TK16`、`DN5`、`DN14`、`DN15`、`ST4`、`ST6`、`ST15`、`ST16`，以及各条标为“部分完成”的尾项如 `WS17`、`WS25`、`RV8`、`RV17`、`RV24`、`ST14`、`ST18`）
- **修改方向**：
  - 用 `scripts/build-app.sh` 打出本地包在真实 macOS 桌面逐项点击走查，把已通过项在两份文档中勾掉，未修复的小项顺手补齐；实现 `FS8` 减少飞书「最近通信」刷屏。

### P3-3：统一用户可见文本中的旧品牌名，同步路线图文档
- **旧品牌文本清理**：检查用户可见日志/提示/文档中仍写死 `AgentBell` 或 `CodeMarten` 的位置（仅改用户可见文案，**不动**兼容路径、Bundle ID、UpdateSwap 协议常量）：
  - `Sources/AgentBell/main.swift:28`（启动日志）
  - `Sources/AgentBell/Feishu/FeishuChannel.swift:553`（回复卡片文本“AgentBell 对 Claude Code 是只读的…” → 改用 `AppBrand.displayName`）
  - 检查 `docs/ui-review-2026-12-04.md` 提到的 `TK29`、`ST24`、`DN25`（`UI_DESIGN.md` 中的 `CodeMarten` 残留）及 `Sources/BellCore/` 中面向用户的错误提示。
- **更新 `ROADMAP-3.0.md`**：根据当前 `v2.44.0` 现状刷新路线图状态，明确接下来是先推进 Codex 支持（阶段 1–5）还是继续深化飞书/团队工作流。

---

## 验收命令（每轮修改后执行）

```bash
# 1. 默认工具链构建与主工程测试（P0 完成后必须全绿）
swift build
swift test

# 2. 本地子包测试（不能省略）
swift test --package-path Packages/key-vault-kit
swift test --package-path Packages/peer-message-kit

# 3. 应用打包与发布包校验（不自动启动）
bash scripts/build-app.sh --no-launch
bash scripts/verify-release-package.sh
bash scripts/verify-update-archives.sh
```
