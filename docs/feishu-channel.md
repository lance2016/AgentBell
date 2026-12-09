# 飞书远程通道

飞书是 AgentBell 的一个远程入口：在飞书里私聊机器人，或在群里 @ 它，AgentBell 收到后处理并回复。AgentBell 仍是唯一管会话的地方，飞书这边不碰 Claude Code 的进程。

现在做完的是：连接、收消息、主动发消息（P0），只读指令和会话提醒（P1），发 MR 链接审查代码，用自己配的模型回复闲聊，按人分权限，在飞书里提需求。往会话里送话还没做，原因见文末。

## 1. 配置

### 飞书开放平台（只做一次）

1. 在[飞书开放平台](https://open.feishu.cn/app)建一个企业自建应用，加上「机器人」能力。
2. 权限管理里开通：
   - `im:message:send_as_bot`：以应用身份发消息
   - `im:message.p2p_msg:readonly`：读取用户发给机器人的单聊消息
   - `im:message.group_at_msg:readonly`：读取群里 @ 机器人的消息
   - `contact:user.base:readonly`：可选，「成员和权限」里自动显示名字
   - `im:chat:readonly`（获取群组信息）：可选，「发到」里的群显示群名，没开时显示 chat_id 末六位
3. 事件与回调 › 事件配置：订阅方式选「使用长连接接收事件」，添加事件 `im.message.receive_v1`（接收消息）。
   - 选长连接时，开放平台要求先有一个客户端连上才能保存。先做完下面 AgentBell 的配置并连接，再回来保存。
4. 发布版本，等管理员审核通过。把机器人拉进要用的群。

### AgentBell

1. 设置 › 飞书机器人 › 应用凭证 › 填写…，填 App ID 和 App Secret（在开放平台应用页「凭证与基础信息」）。
2. 打开「启用飞书」，状态变成「已连接」。
3. 在飞书里私聊机器人发一句话。「最近通信」里会出现一行「不在白名单，已忽略」和你的 open_id，点「加入名单…」。弹窗会去飞书通讯录查名字（需要权限 `contact:user.base:readonly`，没开通就自己填），再选角色或勾选权限，至少勾一项才能添加。
   - open_id 每个应用各不相同，只能从这个应用收到的消息里拿，不能用别的应用查到的。
4. 再发 `/agent help`，机器人回一张卡片，列出能用的指令。
5. 在群里 @ 机器人发 `/agent list`，同样会回复。之后「推送 › 发到」里就能选这个群，点「测试」发一张卡片。
6. 想让机器人接闲聊：「闲聊 › 模型接口 › 填写…」，选接口类型，填接口地址（到版本号为止，比如 `https://api.example.com/v1`）、模型和 API Key，点「测试连接」看到「已连通」再保存，然后打开「用模型回复闲聊」。

同一个应用不要在两台电脑上同时连：飞书会把每条消息随机推给其中一个连接。

## 2. 安全

- App Secret 只存在登录钥匙串里单独的一项（服务名 `com.agentbell.AgentBell.feishu`），不进 UserDefaults、配置文件、日志和 Git。存好后界面不再显示它。
- 白名单默认是空的，空的时候谁的消息都不处理。
- **按人分权限**：「成员和权限」里每人单独勾选能用的功能：查看会话、审查代码、闲聊、提需求。没勾的功能，这个人发了会收到一句「你还没有某某权限」，不会执行。帮助卡片只列他能用的功能。功能自己的开关（比如闲聊开没开）照旧，两个条件都满足才生效。
  - 新成员默认一项都不勾。添加时选一个角色填好勾选，再按需调整：「开发」是全部，「测试和产品」是提需求和闲聊，「只闲聊」只有闲聊。只存勾选结果，不存角色，以后改角色的定义不会影响已经加的人。
  - 2.37 及更早加的人，升级后有「查看会话、审查代码、闲聊」，和原来能做的一样，没有「提需求」。
  - 会话提醒只发给有「查看会话」的人；「发到」里也只列这些人，以及他们 @ 过机器人的群。
  - 不在名单上的人私聊机器人或在群里 @ 它，机器人回一句「还没有开通，管理员开通后再发一次」，每人每天最多一次，晚到的消息不回。「最近通信」里照旧有「加入名单…」。
- 群里只处理 @ 机器人的消息。别的应用和机器人发的消息一律忽略，推给别的应用的事件也忽略。
- 同一条消息（按 message_id 和 event_id）只处理一次。每人每分钟最多 10 条，多的忽略。发出超过 2 分钟才送到的消息（断线重连后飞书补发的）只记录，不处理，免得旧指令晚了才执行。
- 飞书消息是不可信输入：只和固定的指令表比对，不执行 Shell，不当作提示词传给 Claude。闲聊是唯一的例外，见下一条。每条指令都写进日志（`audit: command …`，带发送人和会话）。
- 审查是唯一会用到 Claude 的指令，但从消息里只取一个 MR 链接，链接前后的话一律丢掉。审查本身和在审查窗口里发起的一样：独立检出，只能读检出里的代码，检出目录自带的设置、钩子和 MCP 不加载。
- 闲聊默认关。打开后，不是指令、也没有 MR 链接的话原样发到你配置的模型接口，同一个聊天最近 10 轮问答一起发，作为上下文。模型拿不到任何工具，也拿不到本机的会话、代码和文件，所以消息里写什么都只影响它回的那句话。上下文只在内存里，30 分钟没人说话、重启或改了接口就清掉。API Key 存在登录钥匙串单独的一项（`com.agentbell.AgentBell.feishu.chat`），和 App Secret 一样存好后不再显示。日志只记谁在哪个聊天里问了、用时和回答字数，不记问题和回答。
- 审查结果卡片只写是哪个 MR（项目、编号、标题、作者、分支）、各级发现的条数和用时，不写发现的内容。完整报告留在本机的审查窗口里。
- 卡片默认只写项目、分支、状态和会话 ID 前 8 位。会话标题、提问、回复和任务名是你自己写的内容，一发出去就到了飞书服务器，所以要打开「卡片里显示具体内容」才会带上。
- 日志（`~/Library/Logs/AgentBell`，分类 `feishu`）记消息 ID、发送人 open_id、chat_id、私聊还是群聊、消息类型、发送时间和处理结果，不记消息内容。连接地址里带票据，日志只写主机名。

## 3. 指令和提醒

| 指令 | 回什么 |
|---|---|
| `/agent help`（或「帮助」） | 指令列表 |
| `/agent list` | 开着的会话，等你和出错的排前面，每行：灯、项目、分支、状态和时长、ID 前 8 位 |
| `/agent status` | 各状态的会话数，进行中的开发任务按阶段计数 |
| `/agent sessions` | 开着的会话加最近关掉的 5 个 |
| `/agent session <ID>` | 一个会话的详情，ID 写前几位就行；前缀对上多个时列出来让你挑 |

- **审查代码**：消息里有一个 GitLab MR 链接就开始审查，群里要 @ 机器人，链接前后可以有别的话；也可以写 `/agent review <链接>`。只认完整链接，`!12` 和分支名不算。
  - 收到后回「开始审查 项目 !编号」。审完、失败或者最新提交已经审过，再回一张卡片，都回复在原消息下面，在哪个聊天里发的就回到哪里，跟「发到」无关。
  - 仓库按链接里的项目去对本机仓库的 origin，候选和审查窗口一样：开着或最近的会话的项目、置顶项目、开发任务的仓库、在审查窗口里手动选过的仓库。一个都对不上、或者对上不止一个，当场回原因。
  - 同一个 MR 正在审，回「正在审查」；最新提交已经有报告，回「已经审过」，不重跑。分支落后目标分支、`glab` 没登录等失败，回失败原因。
  - 模型用「审查设置」里的默认模型，没有关注点。报告和在窗口里发起的一样，存进审查窗口。
  - 在审查窗口里发起的审查，做完或失败时按「推送」的规则发到「发到」：默认只在离开电脑时发。
- **闲聊**：打开「用模型回复闲聊」并配好接口后，不是指令、也没有 MR 链接的话交给模型，回答以不带标题的卡片回复在原消息下面。模型没回上时回一句原因，「最近通信」里标红。没打开或没配好时照旧回指令列表。
  - 接口类型现在只有 Chat Completions：请求发到「接口地址 + `/chat/completions`」，带 `Authorization: Bearer <API Key>`。Responses 已经占好位置，选不了，以后加上时按类型换路径和格式。Claude 的接口不在计划里。
  - 地址末尾多写的 `/`、整段粘贴的 `…/chat/completions` 会自动去掉；弹窗下方显示最终的请求地址。
  - 回答里的 `#` 标题会变成粗体，因为飞书卡片不支持标题；超过 6000 字的部分省略。
- **提需求**：有「提需求」权限的人发「提需求 内容」（群里要 @ 机器人），模型整理成标题、背景、期望、验收标准，回一张「需求草稿 R-0012」卡片，缺什么写在卡片上。草稿存进麦麦的「需求」页，状态是「草稿」。
  - 提出人回复这张卡片：发「确认」提交，状态变成「待评估」，麦麦发一条通知；发「取消」撤回；发别的话当作补充，重新整理后回一张新的草稿卡片。别人回复这张卡片只会收到「只有提出人能改」。
  - 模型没配或出错时照样建草稿，正文就是原话，标「待整理」，需求不会丢。原话存在需求文件夹的 `sources/` 里。
  - 7 天没确认的草稿自动撤回。卡片按钮还没做（要先实测卡片回调），所以用回复文字确认。
- 发的不是指令时（闲聊没打开）回指令列表；如果是在回复一张会话提醒卡片，就说明现在只能查看、不能把话送进会话。
- **会话提醒**：会话等你确认、出错、长回合做完时，往「发到」选的会话发一张卡片。发到群里时，群里的人都能看到。机器人被移出群后，第一次发送失败就把这个群从「发到」里去掉。哪几种要提醒、多长算长回合，跟「设置 › 通知」走。默认只在离开电脑时发（5 分钟没动键盘鼠标，或锁屏），可以改成一直发或不发。
- **消息和会话的关联**：每张提醒卡片记下它是哪个会话的。回复这张卡片发 `/agent session`，不写 ID 也知道是哪个，几个会话同时在跑也不会串。关联只在内存里，重启后要写 ID。

## 4. 结构

```
飞书 ──长连接──▶ FeishuConnection ──payload──▶ FeishuChannel ──▶ FeishuEvent.parse ──▶ RemoteGate ──▶ 回复
                    （帧、心跳、ACK、重连）       （状态、名单、最近通信）   （转成 RemoteMessage）   （去重、名单、@、限流）
回复和主动发送 ──▶ FeishuClient ──HTTPS──▶ 飞书开放平台
```

| 模块 | 位置 | 做什么 |
|---|---|---|
| `FeishuFrame` | `Sources/BellCore/Feishu/FeishuFrame.swift` | 长连接的 protobuf 帧编解码、ping、ACK、分片拼接 |
| `FeishuEvent`、`RemoteMessage` | `Sources/BellCore/Feishu/FeishuEvent.swift` | 解析 `im.message.receive_v1`，text 和 post 转成纯文本，认出 @ 机器人；`RemoteMessage` 不带飞书格式，以后接别的渠道也产出它 |
| `RemoteGate` | `Sources/BellCore/Feishu/RemoteGate.swift` | 去重、白名单、群里要 @、限流、过期 |
| `RemoteCommand`、`RemoteReport` | `Sources/BellCore/Feishu/RemoteCommand.swift` | 指令解析；指令回复和会话提醒的卡片，决定哪些内容能出现在卡片里 |
| `RemoteReview` | `Sources/BellCore/Feishu/RemoteReview.swift` | 从消息里认出要审的 MR；审查的开始、完成、已审过、失败卡片 |
| `RemoteReviews` | `Sources/AgentBell/Feishu/RemoteReviews.swift` | 找本机仓库、调 `ReviewStore` 开始审查，记住每次审查是哪条消息发起的，结束时回复到那里；窗口里发起的推到「发到」 |
| `RemoteChat` | `Sources/BellCore/Feishu/RemoteChat.swift` | 闲聊：`ChatAPI` 接口类型和路径、`ChatEndpoint` 地址整理、`ChatRequest` 请求和回答解析（OpenAI 和网关两种错误格式）、`ChatMemory` 每个聊天的上下文、卡片文字整理 |
| `FeishuChat` | `Sources/AgentBell/Feishu/FeishuChat.swift` | 闲聊的设置和钥匙串、发请求、测试连接 |
| `RemoteCapability`、`RemoteRole` | `Sources/BellCore/Feishu/RemoteCapability.swift` | 权限种类和角色模板 |
| `RemoteRequirements` | `Sources/AgentBell/Feishu/RemoteRequirements.swift` | 飞书里提需求：整理草稿、确认、取消、补充，记住每张卡片是哪条需求 |
| `FeishuAPI`、`FeishuCard` | `Sources/BellCore/Feishu/FeishuAPI.swift` | 请求和回复的格式、错误码说明、重连间隔、卡片 JSON |
| `FeishuClient` | `Sources/AgentBell/Feishu/FeishuClient.swift` | 所有 HTTPS 调用：换长连接地址、tenant_access_token（缓存，过期前 5 分钟或飞书说失效时重取）、发消息、回复、机器人信息 |
| `FeishuConnection` | `Sources/AgentBell/Feishu/FeishuConnection.swift` | 一次只有一个 WebSocket；按服务端下发的间隔 ping，两个间隔没动静就重连；断线后 1–6 秒、5、15、30、60 秒再到 2 分钟重试；网络恢复或唤醒时立即重连；凭证错这类重试也没用的错误直接停下 |
| `FeishuChannel` | `Sources/AgentBell/Feishu/FeishuChannel.swift` | 设置、钥匙串、给界面的状态、最近通信、回复指令、推送会话提醒（复用 `Notices.changes`，和系统通知同一套判断） |
| 设置页 | `Sources/AgentBell/Settings/ChannelSettings.swift`、`ChatEndpointEditor.swift` | 飞书机器人；闲聊模型接口弹窗 |

没有用官方 SDK：飞书没有 Swift SDK，Rust 只有社区版。长连接协议在官方 Go SDK（`larksuite/oapi-sdk-go` 的 `ws` 目录）里是公开的，只有「HTTP 换地址 + WebSocket 上的 protobuf 帧」两步，用 `URLSession` 自己实现，帧编解码加连接管理五百行左右，不加依赖，也不用起 Node 或 Python 常驻进程。

## 5. 还没做的

- AgentBell 对 Claude Code 是只读的：会话列表来自 `claude agents --json`，状态来自钩子，没有往会话里写字的通道。往终端注入按键不可靠也危险，不做。可以评估的正式接口是 Claude Code 的钩子：`PermissionRequest` 钩子能回允许或拒绝，`Stop` 钩子能让会话带一句话继续。要先实测，再决定。
- 卡片按钮的回调走同一条长连接（帧类型 `card`），要校验操作人在白名单里、卡片是这台 AgentBell 发的。
