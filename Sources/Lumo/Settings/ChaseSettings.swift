import BellCore
import SwiftUI

/// 催审查: how a reviewer's Feishu account is found from their GitLab username.
struct ChaseSection: View {
    @AppStorage(RemoteChase.Key.domain) private var domain = ""
    @AppStorage(RemoteChase.Key.overrides) private var overrides = ""

    var body: some View {
        Section {
            TextField(text: $domain, prompt: Text("example.com")) {
                Text("公司邮箱后缀")
                Text(domain.isEmpty ? "不填就找不到审查人" : "审查人按「GitLab 用户名@\(domain)」找")
            }
            TextField(text: $overrides, prompt: Text("zhangsan zhang.san@example.com"), axis: .vertical) {
                Text("单独设置邮箱")
                Text(overridesNote)
            }
            .lineLimit(1...6)
        } header: {
            Text("催审查")
        } footer: {
            Text("只有管理员能用：私聊机器人发「催审查」，或在群里 @ 机器人说「帮我催一下」。机器人用你的 glab 查你提的 MR，"
                + "列出还没审的人，点「发送」后按邮箱私聊每人一张卡片。审查人要在飞书应用的可用范围内，不用装 LUMO")
        }
    }

    private var overridesNote: String {
        let count = ReviewChase.parseOverrides(overrides).count
        return count == 0 ? "一行一个：GitLab 用户名 邮箱。用户名和邮箱前缀对不上的人填这里" : "已设置 \(count) 人"
    }
}
