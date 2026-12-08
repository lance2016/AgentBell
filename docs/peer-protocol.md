# 同事互传协议

同事互传在局域网里点对点传消息。读写这个格式的代码在 `Packages/peer-message-kit`，设计见那里的 `docs/design.md`。这份文档写的是线上格式：任何语言的实现，只要按这里读写，就能和麦麦互通。`docs/peer-protocol/examples/` 里是样例，`Tests/BellCoreTests/PeerWireTests.swift` 检查麦麦读写它们的结果和样例一致。改格式时，代码、样例和这份文档一起改。

## 发现

- 每份开着接收的麦麦用 Bonjour 广播 `_agentbell._tcp` 服务，服务名就是用户的显示名。
- TXT 记录：
  - `id`：设备 ID，一个 UUID，装好后生成一次，之后不变。用来认出自己、区分同名的同事。
  - `avatar`：头像 emoji。
  - `gitlab`：GitLab 用户名的 SHA-256 摘要，逗号分隔。只发摘要，不发用户名。
  - `pv`：协议级别，整数。没有这个键的是早期版本，按 1 处理。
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
| `kind` | 字符串 | `review`、`test`、`nudge`、`message` 之一。 |
| `sender` | 字符串 | 显示名，不能为空，最多 100 字。 |
| `senderID` | 字符串，可省略 | 发送方的设备 ID，和它 TXT 记录里的 `id` 相同，必须是 UUID。2.27.2 起每条都带；接收方靠它找到回复对象，没有时退回按名字和头像找。 |
| `avatar` | 字符串，可省略 | 头像 emoji。 |
| `sentAt` | 字符串 | ISO 8601 时间，UTC，例如 `2026-12-04T08:05:30Z`。 |
| `report` | 字符串 | 审查报告，Markdown。`review` 和 `test` 必须非空，其他类型为空字符串。 |
| `repository` | 字符串，可省略 | 发送方本机的仓库目录名，最多 200 字。 |
| `mergeRequest` | 字符串，可省略 | `nudge` 必填：GitLab MR 链接。 |
| `title` | 字符串，可省略 | `nudge` 的 MR 标题，最多 500 字。 |
| `head` | 字符串，可省略 | `nudge` 时 MR 所在的提交。 |
| `text` | 字符串，可省略 | `message` 必填：非空，最多 2000 字。 |

各类型的样例：`review.json`、`test.json`、`nudge.json`、`message.json`。`message-without-sender-id.json` 是 2.27.2 之前的版本发出的样子。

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
| `too_large` | 超过 1 MB |
| `nudges_off` | 对方关闭了戳一戳 |
| `muted` | 对方设置了这个 MR 不再提醒 |
| `already_reviewed` | 对方已经审过这个 MR 的最新提交 |
| `not_saved` | 对方没能把消息存到磁盘 |
| `unavailable` | 对方的麦麦正在退出 |

2.26 之前的版本只回 `error`，没有 `code`。读到不认识的 `code` 时，按文字原因处理。

## 兼容规则

- 加新的 `kind` 或新字段，不改 `version`。
- 接收方遇到不认识的 `kind`，回 `unsupported_kind`；遇到不认识的字段，忽略。
- 写出 JSON 时，值为空的可省略字段直接省略，不写 `null`。
