import AppKit
import BellCore
import BellUI
import SwiftUI

/// A titled card on the requirement page.
struct RequirementCard<Content: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.groupName)
                if let count {
                    Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .accessibilityAddTraits(.isHeader)
            CardDivider()
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }
}

/// Where one source came from: kind and place, who and when, who recorded it, its own
/// details, and the way back to the original words or link.
struct SourceRow: View {
    let source: RequirementSource
    let isFirst: Bool
    let hasOriginal: Bool
    let read: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: source.kind.symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.summary)
                    if isFirst {
                        Text("最初来源").font(.rowMeta).foregroundStyle(.secondary)
                    }
                }
                Text(line)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                ForEach(details, id: \.0) { key, value in
                    Text("\(key)：\(value)")
                        .font(.rowMeta)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if hasOriginal {
                Button("查看原文", action: read)
            }
            if let link = source.link, let url = URL(string: link), url.scheme == "https" {
                Button("打开链接") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(12)
    }

    /// 张三提出 · 机器人记录 · 12月10日 10:21
    private var line: String {
        let who = source.reporter.flatMap { $0.name.isEmpty ? nil : "\($0.name)提出" }
        let recorder = source.capturedBy.isEmpty ? nil : "\(source.capturedBy)记录"
        let when = source.capturedAt.formatted(.dateTime.month().day().hour().minute())
        return [who, recorder, when].compactMap { $0 }.joined(separator: " · ")
    }

    /// The kind's own facts, named for people where the name is known.
    private var details: [(String, String)] {
        let names = ["sha256": "SHA-256", "path": "文件位置", "chatID": "会话 ID", "messageID": "消息 ID",
                     "revision": "文档版本", "section": "章节", "sessionID": "Claude 会话 ID", "directory": "目录"]
        let hidden: Set = ["chatKind", "sentAt"]
        return source.details.keys.sorted().filter { !hidden.contains($0) }.compactMap { key in
            source.details[key].map { (names[key] ?? key, $0) }
        }
    }
}

/// The words of a source as they were when it was recorded.
struct OriginalTextSheet: View {
    let title: String
    let text: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("原文 · \(title)").font(.headline).padding(.top, 16).padding(.bottom, 12)
            ScrollView {
                Text(text.isEmpty ? "原文文件不见了" : text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .frame(minHeight: 160, maxHeight: 420)
            .background(BellLayout.insetFill)
            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520)
    }
}
