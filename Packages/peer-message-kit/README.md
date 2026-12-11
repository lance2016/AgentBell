# peer-message-kit

给 macOS 小工具用的局域网点对点消息底层：发现同事、传消息、传附件。业务（比如审查报告、戳一戳、聊天）在上面注册自己的消息类型，不用改这个包。

底下收发消息的是 Rust 写的核心（`Packages/peer-core`）：mDNS 发现、加密签名的交换、首次见面记下对方密钥、离线发件箱、每天的收件上限，都在核心里，macOS、Windows、Linux 用的是同一份代码。这个包通过 C 接口驱动它（`PeerRuntime/CoreNode.swift`）。

- `PeerWire`：消息类型协议（`PeerPayload`）、头字段、附件清单、答复和拒收码。
- `PeerTransport`：`PeerEndpoint`，一个在线的同事。
- `PeerRuntime`：App 持有的 `Messenger`。管身份（显示名、头像、设备 ID、拉黑）、启停、对端列表；注册消息类型并分发收到的消息；发送、重试和发件箱交给核心；附件按 SHA-256 存在 `PeerBlobStore`。
- `PeerChat`：聊天（文字、图片、表情、文件），会话存储。

放在 LUMO 仓库的 `Packages/peer-message-kit`，不单独发布。LUMO 用 `.package(path: "Packages/peer-message-kit")` 引用。先编出核心（要装 Rust），再跑本包的测试：

```sh
Packages/peer-core/scripts/build-xcframework.sh
swift test --package-path Packages/peer-message-kit
```

改了 Rust 以后要重新编核心。SwiftPM 不会因为核心的库变了就重新链接，测试结果不对时，删掉 `.build` 里的测试产物再跑。

定义一种消息，注册，发送：

```swift
struct Ping: PeerPayload {
    static let kind: PeerKindName = "ping"
    let text: String
}

let messenger = Messenger(.init(identity: PeerIdentity(prefix: "peer"),
                                attachments: supportFolder.appendingPathComponent("Attachments")))
messenger.register(Ping.self) { incoming in print(incoming.header.sender, incoming.payload.text) }
messenger.start()
try await messenger.send(Ping(text: "hi"), to: messenger.peers[0])
```

核心广播 `_dazi._tcp` 服务，App 要把它写进 Info.plist 的 `NSBonjourServices`，还要有 `NSLocalNetworkUsageDescription`。要求 macOS 14、Swift 6。线上格式见 `Packages/peer-core/docs/protocol.md`，设计见 [docs/design.md](docs/design.md)。
