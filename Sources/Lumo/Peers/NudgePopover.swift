import BellCore
import BellUI
import PeerTransport
import PeerWire
import SwiftUI

/// 戳一下审查人: the MR's reviewers as GitLab lists them, each with whether they can be
/// nudged now: online, not nudged a moment ago, not nudged enough today.
struct NudgePopover: View {
    let mergeRequest: String
    let peers: PeerExchange

    @State private var target: NudgeTarget?
    @State private var failure: String?
    @State private var sending: String?
    /// What came of a nudge, by reviewer username.
    @State private var outcomes: [String: (failed: Bool, text: String)] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("戳一下审查人").font(.headline)
            if let failure {
                InlineError(failure)
                ToolSetupHint(message: failure)
            } else if let target {
                if target.reviewers.isEmpty {
                    Text("这个 MR 还没有审查人，先在 GitLab 上指定一位。").foregroundStyle(.secondary)
                } else {
                    ForEach(target.reviewers, id: \.username) { reviewer in row(reviewer, of: target) }
                }
                if peers.status != .ready {
                    HStack(spacing: 8) {
                        Text(ProfileCard.status(peers.status, found: 0)).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("打开同事互传设置…", action: peers.openSettings)
                    }
                    .font(.callout)
                }
                Text("对方的桌面角色会跳一下并弹出提醒。同一个 MR 每人半小时只能戳一次，一天最多 3 次")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读 MR 的审查人…").foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .task {
            do {
                target = try await NudgeTarget.load(mergeRequest)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func row(_ reviewer: NudgeTarget.Reviewer, of target: NudgeTarget) -> some View {
        let peer = peers.peers.first { $0.isPerson(reviewer.text) }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                PeerAvatar(emoji: peer?.avatar, size: 24)
                Text(reviewer.displayName).lineLimit(1)
                Spacer(minLength: 8)
                if let peer, peers.status == .ready {
                    if let next = peers.nextNudge(of: target.url, to: peer) {
                        Text("\(NudgePolicy.waitText(until: next)) 后可再戳").foregroundStyle(.secondary)
                    } else {
                        Button(sending == reviewer.username ? "正在戳…" : "戳一下") { nudge(reviewer, peer, target) }
                            .disabled(sending != nil)
                    }
                } else if peers.status == .ready {
                    Text("不在线").foregroundStyle(.secondary)
                        .help("对方要开着 \(AppBrand.displayName)，和你在同一个局域网，并且用过「待我审查」，\(AppBrand.displayName) 才认得出是谁")
                } else {
                    Text("戳不了").foregroundStyle(.secondary)
                        .help(ProfileCard.status(peers.status, found: 0))
                }
            }
            if let outcome = outcomes[reviewer.username] {
                if outcome.failed {
                    InlineError(outcome.text)
                } else {
                    Text(outcome.text).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func nudge(_ reviewer: NudgeTarget.Reviewer, _ peer: PeerEndpoint, _ target: NudgeTarget) {
        sending = reviewer.username
        Task {
            do {
                try await peers.sendNudge(target, to: peer)
                outcomes[reviewer.username] = (false, "已戳，\(peer.name) 会收到提醒")
            } catch {
                outcomes[reviewer.username] = (true, error.localizedDescription)
            }
            sending = nil
        }
    }
}
