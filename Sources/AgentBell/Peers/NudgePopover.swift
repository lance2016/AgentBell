import BellCore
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
                Text(failure).foregroundStyle(Color.bellRed).fixedSize(horizontal: false, vertical: true)
            } else if let target {
                if target.reviewers.isEmpty {
                    Text("这个 MR 还没有审查人，先在 GitLab 上指定一位。").foregroundStyle(.secondary)
                } else {
                    ForEach(target.reviewers, id: \.username) { reviewer in row(reviewer, of: target) }
                }
                Text("对方的麦麦会跳一下并弹出提醒。同一个人 30 分钟内只能戳一次，同一个 MR 每天最多 3 次。")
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
                Text([peer?.avatar, reviewer.displayName].compactMap { $0 }.joined(separator: " ")).lineLimit(1)
                Spacer(minLength: 8)
                if let peer, peers.status == .ready {
                    if let next = peers.nextNudge(of: target.url, to: peer) {
                        Text("\(next.formatted(date: .omitted, time: .shortened)) 后可再戳").foregroundStyle(.secondary)
                    } else {
                        Button(sending == reviewer.username ? "正在戳…" : "戳一下") { nudge(reviewer, peer, target) }
                            .disabled(sending != nil)
                    }
                } else {
                    Text(peers.status == .ready ? "不在线" : "同事互传没有开启").foregroundStyle(.secondary)
                        .help("对方要开着 \(AppBrand.displayName)，并和你在同一个局域网；显示名要和 GitLab 上的名字或用户名一致")
                }
            }
            if let outcome = outcomes[reviewer.username] {
                Text(outcome.text).font(.callout)
                    .foregroundStyle(outcome.failed ? Color.bellRed : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
