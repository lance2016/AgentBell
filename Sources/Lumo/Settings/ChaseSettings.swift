import BellCore
import BellUI
import SwiftUI

/// 催审查: how a reviewer's Feishu account is found from their GitLab username.
struct ChaseSection: View {
    @AppStorage(RemoteChase.Key.domain) private var domain = ""
    @AppStorage(RemoteChase.Key.overrides) private var overrides = ""

    var body: some View {
        Section {
            LabeledContent {
                TextField("公司邮箱后缀", text: $domain, prompt: Text("example.com"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            } label: {
                Text("公司邮箱后缀")
                Text(domain.isEmpty ? "不填就找不到审查人" : "审查人按「GitLab 用户名@\(domain)」找")
            }
            LabeledContent {
                TextField("单独设置邮箱", text: $overrides, prompt: Text("zhangsan zhang.san@example.com"), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .frame(width: 220)
            } label: {
                Text("单独设置邮箱")
                Text(overridesNote)
            }
        } header: {
            Text("催审查")
        } footer: {
            Text("管理员私聊机器人发「催审查」，或在群里 @ 它说「帮我催一下」，确认后按邮箱私聊每位还没审的人。对方要在飞书应用的可用范围内，不用装 \(AppBrand.displayName)")
        }
    }

    private var overridesNote: String {
        let count = ReviewChase.parseOverrides(overrides).count
        return count == 0 ? "一行一个：GitLab 用户名 邮箱。用户名和邮箱前缀对不上的人填这里" : "已设置 \(count) 人"
    }
}
