import BellUI
import PeerChat
import SwiftUI

/// What the face button opens: the system emoji, which go into the field, and the user's
/// stickers, which send at once. Tabs at the bottom switch between them.
struct ExpressionPicker: View {
    let shelf: StickerShelf
    let chat: ChatCenter
    let insert: (String) -> Void
    let send: (Sticker) -> Void

    enum Tab: String { case emoji, stickers }

    @AppStorage("chat.expressionTab") private var tab = Tab.emoji

    static let width = CGFloat(StickerPicker.columns) * StickerPicker.cell
        + CGFloat(StickerPicker.columns - 1) * 8 + 24

    var body: some View {
        VStack(spacing: 0) {
            switch tab {
            case .emoji: EmojiPicker(insert: insert)
            case .stickers: StickerPicker(shelf: shelf, chat: chat, send: send)
            }
            CardDivider()
            HStack(spacing: 4) {
                tabButton(.emoji, symbol: "face.smiling", label: "表情")
                tabButton(.stickers, symbol: "heart", label: "收藏")
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: Self.width)
    }

    private func tabButton(_ value: Tab, symbol: String, label: String) -> some View {
        Button { tab = value } label: {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(tab == value ? Color.primary : Color.secondary)
                .frame(width: 36, height: 28)
                .background(tab == value ? BellLayout.selectionFill : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
        .help(label)
    }
}

/// 最近使用 above, then every emoji by kind. A click puts one at the end of the message
/// and leaves the picker open for more.
struct EmojiPicker: View {
    let insert: (String) -> Void

    @AppStorage("chat.recentEmoji") private var stored = ""
    /// 最近使用 as it was when the picker opened, so a click does not move what is under
    /// the pointer.
    @State private var recent: [String] = []

    static let cell: CGFloat = 36
    static let columns = 9

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if !recent.isEmpty { section("最近使用", recent) }
                ForEach(ChatEmoji.groups) { group in section(group.title, group.emoji) }
            }
            .padding(12)
        }
        .frame(height: 320)
        .onAppear { recent = ChatEmoji.decode(stored) }
    }

    private func section(_ title: String, _ emoji: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.rowMeta)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: Self.columns), spacing: 0) {
                ForEach(emoji, id: \.self) { item in
                    Button { pick(item) } label: {
                        Text(item)
                            .font(.system(size: 24))
                            .frame(width: Self.cell, height: Self.cell)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BellButtonStyle(radius: 6))
                    .accessibilityLabel(item)
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func pick(_ emoji: String) {
        insert(emoji)
        stored = ChatEmoji.encode(ChatEmoji.recent(emoji, before: ChatEmoji.decode(stored)))
    }
}
