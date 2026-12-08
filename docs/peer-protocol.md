# 同事互传协议

同事互传在局域网里点对点传消息。读写这个格式的代码在 `Packages/peer-message-kit`，设计见那里的 `docs/design.md`。这份文档写的是线上格式：任何语言的实现，只要按这里读写，就能和麦麦互通。`docs/peer-protocol/examples/` 里是样例，`Tests/BellCoreTests/PeerWireTests.swift` 检查麦麦读写它们的结果和样例一致。改格式时，代码、样例和这份文档一起改。

## 发现

- 每份开着接收的麦麦用 Bonjour 广播 `_agentbell._tcp` 服务，服务名就是用户的显示名。
- TXT 记录：
  - `id`：设备 ID，一个 UUID，装好后生成一次，之后不变。用来认出自己、区分同名的同事。
  - `avatar`：头像 emoji。
  - `gitlab`：GitLab 用户名的 SHA-256 摘要，逗号分隔。只发摘要，不发用户名。
  - `pv`：协议级别，整数。没有这个键的是早期版本，按 1 处理。
  - `st`：状态，可省略。`meeting` 开会中，`away` 暂时离开（锁屏），`busy` 忙碌；没有这个键就是在线。读不懂的值按在线处理。状态变化时只更新 TXT 记录，不重启监听。
- 同一设备在几个网卡上出现时，按 `id` 只算一个。

## 连接和帧

- 一次连接只发一条消息：发送方连上 TCP，发一帧消息，等接收方回一帧答复，然后断开。
- 一帧 = 4 字节大端长度 + 这么多字节的 UTF-8 JSON。长度必须大于 0，不超过 1 MB（1048576）。
- 发送方默认等 10 秒，收不到答复算超时。

## 消息

| 字段 | 类型 | 说明 |
|---|---|---|
| `version` | 整数 | 协议版本，现在是 `1`。旧版本读不了新格式时才加一。 |
| `id` | 字符串 | 这条消息的 UUID，接收方用它命名收件箱文件。 |
| `kind` | 字符串 | `review`、`test`、`nudge`、`message` 之一；级别 2 另有 `hello` 和 `media`（见下文）。`message` 是聊天的文字，由「消息」页收发。 |
| `sender` | 字符串 | 显示名，不能为空，最多 100 字。 |
| `senderID` | 字符串 | 发送方的设备 ID，和它 TXT 记录里的 `id` 相同，必须是 UUID。2.31 起必填，没有的消息回 `unverified`。 |
| `key` | 字符串 | 发送方设备签名公钥（Curve25519），Base64。2.31 起必填。 |
| `sig` | 字符串 | 签名，Base64。签的是去掉 `sig` 之后的整个 JSON 对象，按键排序、带缩进写出的字节（`JSONSerialization` 的 `.prettyPrinted` 加 `.sortedKeys`）。接收方用同样的写法重新写出再验签。 |
| `avatar` | 字符串，可省略 | 头像 emoji。 |
| `sentAt` | 字符串 | ISO 8601 时间，UTC，例如 `2026-12-04T08:05:30Z`。 |
| `report` | 字符串 | 审查报告，Markdown。`review` 和 `test` 必须非空，其他类型为空字符串。 |
| `repository` | 字符串，可省略 | 发送方本机的仓库目录名，最多 200 字。 |
| `mergeRequest` | 字符串，可省略 | `nudge` 必填：GitLab MR 链接。 |
| `title` | 字符串，可省略 | `nudge` 的 MR 标题，最多 500 字。 |
| `head` | 字符串，可省略 | `nudge` 时 MR 所在的提交。 |
| `text` | 字符串，可省略 | `message` 必填：非空，最多 2000 字。 |
| `replyTo` | 对象，可省略 | `message` 回复的那条：`id`（UUID）和 `preview`（那条消息的一行摘要，最多 120 字）。 |
| `name` | 字符串，可省略 | `media` 的附件 `role` 是 `file` 时必填：文件名，一段路径、不以点开头、没有控制字符，最多 200 字。 |
| `action` | 字符串，可省略 | `interaction` 必填：互动的种类，字母、数字和 `-`，最多 32 个。现在用的是 `poke`（戳一戳）。 |
| `fallback` | 字符串，可省略 | `interaction` 必填：接收方不认识 `action` 时，接在发送方名字后面显示的话，例如「戳了戳你」，最多 40 字。 |
| `upTo` | 字符串，可省略 | `read` 必填：读到了对方的哪条消息（含这条）。只在对方在线时发一次，发不出去就算了，不进发件箱。 |
| `target` | 字符串，可省略 | `revoke` 必填：要撤回的消息 id。接收方只撤回同一台设备发来的消息，找不到就当没收到这条撤回，照常回 `{}`。 |

各类型的样例：`review.json`、`test.json`、`nudge.json`、`message.json`。样例里没有 `key` 和 `sig`，只用来核对字段格式。`message-without-sender-id.json` 是 2.27.2 之前的版本发出的样子，2.31 起不再接收。

### 签名和设备身份

每台设备第一次启动时生成一对签名密钥，私钥只留在本机。接收方第一次收到某个设备 ID 的消息时，记下它带的公钥；以后这个设备 ID 只认这把公钥，换了公钥或签名不对都回 `unverified`。这样局域网里的其他人没法冒充已经聊过的同事。

签名只证明“是谁发的”，不证明“发给了谁”：有人在 Bonjour 上冒用同事的设备 ID，仍可能收到发给那位同事的消息。

## 答复

接收方存好消息后回 `{}`。不收时回：

```json
{ "code": "nudges_off", "error": "对方关闭了戳一戳" }
```

`error` 是给人看的原因。`code` 是给程序判断的，可能的值：

| code | 含义 |
|---|---|
| `invalid` | 格式不对，或缺了这个类型需要的字段 |
| `unsupported_kind` | 接收方不认识这个 `kind` |
| `version_mismatch` | `version` 不同 |
| `too_large` | 超过 1 MB，或附件超过接收方的上限 |
| `nudges_off` | 对方关闭了戳一戳 |
| `muted` | 对方设置了这个 MR 不再提醒 |
| `already_reviewed` | 对方已经审过这个 MR 的最新提交 |
| `not_saved` | 对方没能把消息存到磁盘 |
| `blocked` | 对方不接收这台设备的消息 |
| `limited` | 这台设备今天发得太多，对方暂时不收 |
| `unverified` | 没有签名、签名不对，或这台设备换了公钥 |
| `interactions_off` | 对方关闭了戳一戳 |
| `unavailable` | 对方的麦麦正在退出 |

2.26 之前的版本只回 `error`，没有 `code`。读到不认识的 `code` 时，按文字原因处理。

## 协议级别、`hello` 和附件

2.30 起，TXT 记录里的 `pv` 是 2。级别 2 多了两样东西，只发给 `pv` 至少是 2 的对方：

- **`hello`**：`kind` 为 `hello`、只有头字段的消息。对方回答时在答复里带上 `capabilities`：

  ```json
  { "capabilities": { "level": 2, "kinds": ["message", "nudge", "review", "test"], "maxAttachment": 0 } }
  ```

  `kinds` 是它收的类型，`maxAttachment` 是单个附件的上限（字节），0 表示不收附件。发送方按设备缓存这个结果，对方下线后作废。

- **附件**：头字段里的 `attachments` 是一个列表，每一项：

  | 字段 | 类型 | 说明 |
  |---|---|---|
  | `sha256` | 字符串 | 内容的 SHA-256，64 位小写十六进制。接收方只用它命名文件 |
  | `size` | 整数 | 字节数，大于 0 |
  | `mime` | 字符串 | 例如 `image/png` |
  | `role` | 字符串 | 业务怎么用它，例如 `image`、`sticker` |
  | `width`、`height` | 整数，可省略 | 图片的像素宽高 |

  一条消息最多 16 个附件。交换过程：

  1. 发送方发消息帧。
  2. 接收方检查完，把它还没有的附件列在答复的 `need` 里：`{"need": ["<sha256>", …]}`。全都有就直接给最终答复。
  3. 发送方按 `need` 的顺序，把每个附件切成不超过 256 KB 的帧依次发出。每个附件的长度就是清单里的 `size`，帧里没有别的内容。
  4. 接收方核对哈希，对不上就回 `invalid`；全部收好后给最终答复。

  附件只能出现在级别 2 才有的类型上。级别 1 的类型（`review`、`test`、`nudge`、`message`）不能带附件，否则老版本会只存文字、丢掉附件，还回答「收到了」。

## 兼容规则

- 加新的 `kind` 或新字段，不改 `version`。
- 接收方遇到不认识的 `kind`，回 `unsupported_kind`；遇到不认识的字段，忽略。
- 写出 JSON 时，值为空的可省略字段直接省略，不写 `null`。
