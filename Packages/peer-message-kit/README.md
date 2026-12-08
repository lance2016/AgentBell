# peer-message-kit

给 macOS 小工具用的局域网点对点消息底层：发现同事、传消息、传附件。业务（比如审查报告、戳一戳、聊天）在上面注册自己的消息类型，不用改这个包。

- `PeerWire`：纯协议，不碰网络。帧、信封（头字段加各类型自己的字段，平铺在一个 JSON 对象里）、消息类型、答复和拒收码、附件清单，以及一次连接里的交换过程：先发消息，对方说缺哪些附件，再分块发过去，最后对方答复。用内存管道就能测。
- `PeerTransport`：Bonjour 发现和 TCP 连接。连接按「多久没有进展」超时，不按总时长，所以大附件也能传完。
- `PeerRuntime`：App 持有的 `Messenger`。管身份（显示名、头像、设备 ID、拉黑）、启停、对端列表；注册消息类型并分发收到的消息；发送前查对方的级别和能力，连不上时按类型的策略重试；附件按 SHA-256 存在 `PeerBlobStore`；每台设备每天的条数和字节数有上限。

放在 AgentBell 仓库的 `Packages/peer-message-kit`，不单独发布。AgentBell 用 `.package(path: "Packages/peer-message-kit")` 引用；本机的其他 App 用指向这个目录的路径引用。改完先跑本包的测试：

```sh
swift test --package-path Packages/peer-message-kit
```

定义一种消息，注册，发送：

```swift
struct Ping: PeerPayload {
    static let kind: PeerKindName = "ping"
    let text: String
}

let messenger = Messenger(.init(serviceType: "_myapp._tcp", identity: PeerIdentity(prefix: "peer"),
                                attachments: supportFolder.appendingPathComponent("Attachments")))
messenger.register(Ping.self) { incoming in print(incoming.header.sender, incoming.payload.text) }
messenger.start()
try await messenger.send(Ping(text: "hi"), to: messenger.peers[0])
```

每个 App 用自己的 Bonjour 服务类型，并写进 Info.plist 的 `NSBonjourServices`，还要有 `NSLocalNetworkUsageDescription`。要求 macOS 14、Swift 6。线上格式见 AgentBell 的 `docs/peer-protocol.md`，设计见 [docs/design.md](docs/design.md)。
