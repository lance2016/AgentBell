import BellCore
import BellUI
import SwiftUI

/// A pasted JWT's header, payload and expiry, decoded on this Mac. The token is kept only
/// while the page is open, and its signature is not checked.
struct JWTCard: View {
    @State private var input = ""

    private var isEmpty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "JWT 解码", symbol: "person.badge.key")
            TextField("JWT", text: $input, prompt: Text("粘贴 token，可以带 Bearer 前缀"), axis: .vertical)
                .labelsHidden()
                .font(.toolCode)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
            if isEmpty {
                Text("只在本机解码，不联网，也不保存")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
            } else {
                CardDivider()
                switch JWTDecoder.decode(input) {
                case .success(let token): decoded(token)
                case .failure(let failure): InlineError(failure.message)
                }
            }
        }
        .toolCard()
    }

    private func decoded(_ token: JWTDecoder.Decoded) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            validity(token)
            if token.issuedAt != nil || token.notBefore != nil || token.expires != nil {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                    timeRow("签发", token.issuedAt)
                    timeRow("生效", token.notBefore)
                    timeRow("过期", token.expires)
                }
            }
            jsonBox("载荷", token.payload)
            jsonBox("头部", token.header)
        }
    }

    private func validity(_ token: JWTDecoder.Decoded) -> some View {
        let state = JWTDecoder.validity(of: token, at: .now)
        let text: String
        let color: Color
        switch state {
        case .expired:
            text = "已过期，" + (token.expires?.formatted(.relative(presentation: .named)) ?? "")
            color = .bellRed
        case .notYetValid:
            text = "还没生效，" + (token.notBefore?.formatted(.relative(presentation: .named)) ?? "")
            color = .amberText
        case .valid:
            text = token.expires.map { "有效，" + $0.formatted(.relative(presentation: .named)) + "过期" } ?? "没有过期时间"
            color = .primary
        }
        let algorithm = token.algorithm.map { "算法 \($0)" } ?? "没写算法"
        return VStack(alignment: .leading, spacing: 3) {
            Text(text).font(.rowTitle).foregroundStyle(color)
            Text(algorithm + (token.hasSignature ? "，签名未验证" : "，没有签名"))
                .font(.rowMeta)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func timeRow(_ title: String, _ date: Date?) -> some View {
        if let date {
            ToolValueRow(title: title, value: Timestamp.local(date, in: .current))
        }
    }

    private func jsonBox(_ title: String, _ json: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.rowDetail).foregroundStyle(.secondary)
                Spacer()
                ToolCopyButton(value: json, label: title)
            }
            Text(verbatim: json)
                .font(.toolCode)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        }
    }
}
