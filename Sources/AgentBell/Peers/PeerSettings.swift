import AppKit
import BellCore
import PeerTransport
import PeerWire
import SwiftUI

/// The top of the settings sidebar, as the account sits in System Settings: who
/// colleagues see, and whether they can reach the user now.
struct ProfileCard: View {
    let peers: PeerExchange

    @AppStorage(PeerExchange.Key.displayName) private var savedName = ""
    @AppStorage(PeerExchange.Key.randomName) private var randomName = ""
    @AppStorage(PeerExchange.Key.avatar) private var avatar = ""

    var body: some View {
        let status = Self.status(peers.status, found: peers.peers.count)
        HStack(spacing: 10) {
            PeerAvatar(emoji: avatar, size: 40)
                .overlay(alignment: .bottomTrailing) {
                    if peers.status == .ready {
                        Circle()
                            .fill(Color.greenLamp)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(savedName.isEmpty ? randomName : savedName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                // Whether colleagues can reach the user, said where it is seen first.
                Text(status)
                    .font(.rowMeta)
                    .foregroundStyle(failed ? Color.bellRed : .secondary)
                    .lineLimit(1)
            }
        }
        .help(failedReason.map { "\(status)：\($0)" } ?? status)
        .accessibilityElement(children: .combine)
    }

    private var failedReason: String? {
        if case .failed(let reason) = peers.status { return reason }
        return nil
    }

    private var failed: Bool { failedReason != nil }

    /// How the exchange stands, in the words used wherever it matters.
    static func status(_ status: PeerExchange.Status, found: Int) -> String {
        switch status {
        case .off: "同事互传已关闭"
        case .starting: "同事互传正在启动"
        case .ready: found == 0 ? "同事互传 · 在线" : "同事互传 · \(found) 位同事在线"
        case .failed(let reason): reason.contains("本地网络") ? "同事互传需要本地网络权限" : "同事互传出错了"
        }
    }
}

/// Settings › 同事互传: the name and avatar colleagues see, what to take from them, the
/// colleagues on the network, and the words put before a copied report.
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
    @AppStorage(PeerExchange.Key.readReceipts) private var readReceipts = true
    @AppStorage(PeerExchange.Key.sharesPresence) private var sharesPresence = true
    @AppStorage(PeerExchange.Key.avatar) private var avatar = ""
    @AppStorage(PeerExchange.Key.randomName) private var randomName = ""
    @State private var choosingAvatar = false
    @State private var confirmingReroll = false

    private static let selfTest = "self"
    private static let localNetworkSettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")

    var body: some View {
        Form {
            Section { identity }
            Section("接收") {
                Toggle(isOn: $enabled) {
                    Text("接收同事发来的报告和消息")
                    Text("同一局域网里装了 \(AppBrand.displayName) 的同事可以直接发给你。报告在「审查」›「同事发来」，消息在「消息」页")
                }
                Toggle(isOn: $nudgesEnabled) {
                    Text("接收戳一戳")
                    Text("同事在聊天里戳你，或提醒你审查 MR 时，桌面角色会动一下。同一个 MR 半小时内只提醒一次")
                }
                .disabled(!enabled)
                Toggle(isOn: $sharesPresence) {
                    Text("让同事看到我在开会或离开")
                    Text("会议模式打开时显示「开会中」，锁屏时显示「暂时离开」。关掉后只显示在线")
                }
                .disabled(!enabled)
                Toggle(isOn: $readReceipts) {
                    Text("告诉同事消息已读")
                    Text("看过同事的消息后，对方那边会显示「已读」。关掉后，同事发来的已读你照样能看到")
                }
                .disabled(!enabled)
            }
            if enabled { colleagues }
            Section("复制同事的报告时") {
                TextField("加在报告前面的话", text: $copyPrefix,
                          prompt: Text("例如：先逐条分析下面的评审意见是否成立，等我确认后再改"), axis: .vertical)
                    .lineLimit(2...5)
                Text("贴进会话就能开工。留空只复制报告")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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

    /// The card at the top: the avatar to change, the name to edit, and a new random pair.
    private var identity: some View {
        VStack(spacing: 12) {
            Button { choosingAvatar = true } label: {
                PeerAvatar(emoji: avatar, size: 72)
            }
            .buttonStyle(.plain)
            .help("换头像")
            .accessibilityLabel("头像 \(avatar)，换头像")
            .popover(isPresented: $choosingAvatar, arrowEdge: .bottom) {
                AvatarPicker(avatar: $avatar) { choosingAvatar = false }
            }
            TextField("显示名", text: $name)
                .labelsHidden()
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .focused($nameFocused)
                .onSubmit(commitName)
            Text(savedName.isEmpty ? "随机起的名字，可以改成同事认得出的称呼" : "同事在局域网里看到的你")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("随机换一个", systemImage: "dice") {
                // A name or avatar the user chose is not thrown away unasked.
                // The field counts too: a name typed a moment ago may not be saved yet.
                let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if PeerProfile.isCustomized(name: savedName.isEmpty ? typed : savedName, randomName: randomName,
                                            avatar: avatar) {
                    confirmingReroll = true
                } else {
                    reroll()
                }
            }
            .buttonStyle(.borderless)
            .help("换一个随机名字和头像")
            .confirmationDialog("换成随机的名字和头像？", isPresented: $confirmingReroll) {
                Button("换一个", action: reroll)
            } message: {
                Text("你起的名字和选的头像会被替换。")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func reroll() {
        UserDefaults.standard.set("", forKey: PeerExchange.Key.displayName)
        PeerExchange.rerollRandomName()
        name = PeerExchange.displayName
    }

    private var colleagues: some View {
        Section {
            ForEach(peers.peers) { peer in
                HStack(spacing: 10) {
                    PeerAvatar(emoji: peer.avatar, size: 28)
                    Text(peer.title(among: peers.peers)).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("发消息") { peers.openConversation(peer.deviceID) }
                        .help("在「消息」页和 \(peer.name) 聊")
                    Menu {
                        Button("发测试消息") { confirmingPeer = peer }
                    } label: {
                        Label("更多", systemImage: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .labelStyle(.iconOnly)
                    .fixedSize()
                    .disabled(sending != nil)
                }
            }
            if peers.peers.isEmpty { status }
            LabeledContent {
                Button(sending == Self.selfTest ? "正在发送…" : "发测试消息") {
                    run(Self.selfTest) { try await peers.sendTest(to: nil) }
                }
                .disabled(sending != nil || peers.status != .ready)
            } label: {
                Text("给自己发一条测试消息")
                Text("走一遍网络、收件箱和通知")
            }
            if let outcome {
                if outcome.failed {
                    InlineError(outcome.text)
                } else {
                    Text(outcome.text)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("同事")
        }
    }

    @ViewBuilder private var status: some View {
        switch peers.status {
        case .off, .starting:
            Text("正在启动…").foregroundStyle(.secondary)
        case .ready:
            Text("局域网里还没有找到同事。对方要开着 \(AppBrand.displayName)，并打开接收")
                .foregroundStyle(.secondary)
        case .failed(let reason):
            HStack(spacing: 8) {
                InlineError("出错：\(reason)")
                Spacer(minLength: 8)
                if let url = Self.localNetworkSettings {
                    Button("检查本地网络权限") { NSWorkspace.shared.open(url) }
                        .help("在系统设置 › 隐私与安全性 › 本地网络里允许 \(AppBrand.displayName)")
                }
            }
        }
    }

    private func run(_ id: String, send: @escaping () async throws -> Void) {
        sending = id
        outcome = nil
        Task {
            do {
                try await send()
                outcome = (false, id == Self.selfTest
                           ? "已送达。应该能看到一条通知，「同事发来」里也多了一条测试消息"
                           : "已送达，对方会收到一条通知")
            } catch {
                outcome = (true, "没有送达：\(error.localizedDescription)")
            }
            sending = nil
        }
    }

    /// The default name is kept as empty, so it follows the random one.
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
