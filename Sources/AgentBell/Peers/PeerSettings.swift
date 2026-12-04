import AppKit
import BellCore
import SwiftUI

/// Settings › 工作流 › 代码审查 › 同事互传: the switch, the name colleagues see, and test
/// messages to oneself or a colleague, which take the whole path a report takes without
/// a review.
struct PeerSettings: View {
    let peers: PeerExchange

    @AppStorage(PeerExchange.Key.enabled) private var enabled = true
    @State private var name = PeerExchange.displayName
    @FocusState private var nameFocused: Bool
    /// The test on its way: a colleague's device id, or `selfTest`.
    @State private var sending: String?
    @State private var outcome: (failed: Bool, text: String)?
    /// A test to a colleague waits on this: it rings on their Mac.
    @State private var confirmingPeer: PeerEndpoint?
    @AppStorage(PeerExchange.Key.displayName) private var savedName = ""
    @AppStorage(PeerExchange.Key.copyPrefix) private var copyPrefix = ""
    @AppStorage(PeerExchange.Key.nudgesEnabled) private var nudgesEnabled = true
    @AppStorage(PeerExchange.Key.avatar) private var avatar = ""
    @State private var choosingAvatar = false

    private static let selfTest = "self"
    private static let localNetworkSettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")

    var body: some View {
        Section("同事互传") {
            Toggle(isOn: $enabled) {
                Text("接收同事发来的评审报告")
                Text("同一局域网里装了 \(AppBrand.displayName) 的同事可以把审查报告直接发给你。收到的报告先进「审查」页，由你决定挂到哪个任务。")
            }
            if enabled {
                LabeledContent {
                    HStack(spacing: 6) {
                        TextField("显示名", text: $name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 160)
                            .focused($nameFocused)
                            .onSubmit(commitName)
                        Button {
                            UserDefaults.standard.set("", forKey: PeerExchange.Key.displayName)
                            PeerExchange.rerollRandomName()
                            name = PeerExchange.displayName
                        } label: {
                            Label("换一个随机名字", systemImage: "dice").labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help("换一个随机名字和头像")
                    }
                } label: {
                    Text("显示名")
                    Text(savedName.isEmpty
                         ? "现在是随机名字，同事在「发给同事」里看到的就是它。可以改成大家认得出的称呼；和 MR 有关的地方会显示 GitLab 上的名字"
                         : "同事在「发给同事」菜单里看到的名字")
                }
                LabeledContent {
                    Button {
                        choosingAvatar = true
                    } label: {
                        Text(avatar.isEmpty ? "🙂" : avatar).font(.system(size: 20))
                            .frame(width: 32, height: 28)
                    }
                    .help("换头像")
                    .accessibilityLabel("头像 \(avatar)，换头像")
                    .popover(isPresented: $choosingAvatar, arrowEdge: .bottom) {
                        AvatarPicker(avatar: $avatar) { choosingAvatar = false }
                    }
                } label: {
                    Text("头像")
                    Text("显示在你的名字前面。只广播这个 emoji，不会上传图片")
                }
                Toggle(isOn: $nudgesEnabled) {
                    Text("接收戳一戳")
                    Text("同事提醒你审查 MR 时，桌面上的麦麦会跳一下并弹出提醒。同一个 MR 30 分钟内只提醒一次，每人每天最多 5 次。单个 MR 可以在「待我审查」里右键设为不再提醒。")
                }
                LabeledContent("状态") { status }
                LabeledContent {
                    testButton(Self.selfTest) { try await peers.sendTest(to: nil) }
                } label: {
                    Text("给自己发一条测试消息")
                    Text("走一遍网络、收件箱和通知，不用真的审查")
                }
                ForEach(peers.peers) { peer in
                    LabeledContent(peer.label(among: peers.peers)) {
                        Button(sending == peer.deviceID ? "正在发送…" : "发测试消息") { confirmingPeer = peer }
                            .disabled(sending != nil || peers.status != .ready)
                    }
                }
                if let outcome {
                    Text(outcome.text)
                        .foregroundStyle(outcome.failed ? Color.bellRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("复制报告时加在前面的话")
                Text("同事发来的报告点「复制」时，先放这段话再放报告，贴进会话就能开工。留空只复制报告。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("例如：先逐条分析下面的评审意见是否成立，列出要改的地方，等我确认后再改",
                          text: $copyPrefix, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .confirmationDialog("给 \(confirmingPeer?.name ?? "") 发一条测试消息？",
                            isPresented: Binding(get: { confirmingPeer != nil }, set: { if !$0 { confirmingPeer = nil } }),
                            presenting: confirmingPeer) { peer in
            Button("发送") { run(peer.deviceID) { try await peers.sendTest(to: peer) } }
        } message: { peer in
            Text("\(peer.name) 的电脑会弹一条通知，收件箱里会多一条测试消息。")
        }
        .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
        .onDisappear(perform: commitName)
    }

    @ViewBuilder private var status: some View {
        switch peers.status {
        case .off:
            Text("未开启").foregroundStyle(.secondary)
        case .starting:
            Text("正在启动…").foregroundStyle(.secondary)
        case .ready:
            Text(peers.peers.isEmpty ? "在线，局域网里还没有找到同事" : "在线，找到 \(peers.peers.count) 位同事")
                .foregroundStyle(.secondary)
        case .failed(let reason):
            HStack(spacing: 8) {
                Text("出错：\(reason)").foregroundStyle(Color.bellRed).lineLimit(2)
                if let url = Self.localNetworkSettings {
                    Button("检查本地网络权限") { NSWorkspace.shared.open(url) }
                        .help("在系统设置 › 隐私与安全性 › 本地网络里允许 \(AppBrand.displayName)")
                }
            }
        }
    }

    private func testButton(_ id: String, send: @escaping () async throws -> Void) -> some View {
        Button(sending == id ? "正在发送…" : "发测试消息") { run(id, send: send) }
            .disabled(sending != nil || peers.status != .ready)
    }

    private func run(_ id: String, send: @escaping () async throws -> Void) {
        sending = id
        outcome = nil
        Task {
            do {
                try await send()
                outcome = (false, id == Self.selfTest
                           ? "已送达。应该能看到一条通知，「审查」页的「同事发来」里也多了一条测试消息。"
                           : "已送达，对方会收到一条通知。")
            } catch {
                outcome = (true, "没有送达：\(error.localizedDescription)")
            }
            sending = nil
        }
    }

    /// The default name is kept as empty, so it follows the account's name.
    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = trimmed == PeerExchange.defaultName ? "" : trimmed
        if UserDefaults.standard.string(forKey: PeerExchange.Key.displayName) ?? "" != saved {
            UserDefaults.standard.set(saved, forKey: PeerExchange.Key.displayName)
        }
        name = PeerExchange.displayName
    }
}

/// The preset emoji, and any other single emoji typed in.
private struct AvatarPicker: View {
    @Binding var avatar: String
    let done: () -> Void

    @State private var custom = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 8), spacing: 4) {
                ForEach(PeerProfile.presetAvatars, id: \.self) { emoji in
                    Button {
                        avatar = emoji
                        done()
                    } label: {
                        Text(emoji).font(.system(size: 20)).frame(width: 32, height: 32)
                            .background(emoji == avatar ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(emoji)
                }
            }
            HStack(spacing: 6) {
                TextField("或输入任意一个 emoji", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(useCustom)
                Button("使用", action: useCustom).disabled(custom.isEmpty)
            }
            if invalid {
                Text("只能是一个 emoji").font(.callout).foregroundStyle(Color.bellRed)
            }
        }
        .padding(12)
        .frame(width: 300)
    }

    private func useCustom() {
        guard let emoji = PeerProfile.avatar(custom) else { return invalid = true }
        avatar = emoji
        done()
    }
}
