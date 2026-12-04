import BellCore
import SwiftUI

/// A person on the network: their emoji on a round tile, the same wherever a colleague
/// or the user appears, from the settings card down to an inbox row.
struct PeerAvatar: View {
    let emoji: String?
    var size: CGFloat = 24

    var body: some View {
        Text(emoji ?? "")
            .font(.system(size: size * 0.56))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.07), in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// Which colleague a new message goes to, when one is known.
struct MessageDraft: Identifiable {
    let id = UUID()
    var to: String?
}

/// 写消息: a few lines to a colleague on the network. They get a notification and find
/// it in 同事发来.
struct MessageComposer: View {
    let peers: PeerExchange
    let done: () -> Void

    @State private var to: String?
    @State private var text = ""
    @State private var sending = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    init(peers: PeerExchange, to: String?, done: @escaping () -> Void) {
        self.peers = peers
        self.done = done
        _to = State(initialValue: to ?? peers.peers.first?.deviceID)
    }

    private var recipient: PeerEndpoint? { peers.peers.first { $0.deviceID == to } }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { text.count > PeerMessage.maxText }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("写消息").font(.title3.weight(.semibold))
            if peers.peers.isEmpty {
                Text(peers.status == .ready ? "局域网里还没有找到同事" : "同事互传没有开启")
                    .foregroundStyle(.secondary)
            } else {
                Picker("发给", selection: $to) {
                    ForEach(peers.peers) { peer in
                        Text(peer.label(among: peers.peers)).tag(Optional(peer.deviceID))
                    }
                }
                .disabled(sending)
            }
            TextEditor(text: $text)
                .font(.body)
                .focused($focused)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 120)
                .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? BellLayout.focusRing : BellLayout.hairline, lineWidth: 1))
                .disabled(sending)
                .accessibilityLabel("消息内容")
            HStack(spacing: 12) {
                if let failure {
                    Text(failure).foregroundStyle(Color.bellRed).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("\(text.count) / \(PeerMessage.maxText)")
                        .font(.rowMeta.monospacedDigit())
                        .foregroundStyle(tooLong ? Color.bellRed : .secondary)
                }
                Spacer(minLength: 0)
                Button("取消", action: done).keyboardShortcut(.cancelAction)
                Button(sending ? "正在发送…" : "发送", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(recipient == nil || trimmed.isEmpty || tooLong || sending)
                    .help("⌘↩ 发送")
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { focused = true }
    }

    private func send() {
        guard let recipient else { return }
        sending = true
        failure = nil
        Task {
            do {
                try await peers.sendMessage(text, to: recipient)
                done()
            } catch {
                failure = "没有送达：\(error.localizedDescription)"
            }
            sending = false
        }
    }
}
