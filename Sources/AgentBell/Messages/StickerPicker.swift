import AppKit
import BellUI
import PeerChat
import SwiftUI

/// 收藏: the user's stickers, newest first; a click sends one. Pictures become stickers
/// from a conversation's menu or from a file.
struct StickerPicker: View {
    let shelf: StickerShelf
    let chat: ChatCenter
    let send: (Sticker) -> Void

    @Environment(\.presentTaskOpenPanel) private var presentOpenPanel
    @State private var failure: String?

    static let cell: CGFloat = 64
    static let columns = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("收藏的表情").font(.rowTitle)
                Spacer(minLength: 8)
                Button("从文件添加…", action: pick)
                    .controlSize(.small)
            }
            if shelf.stickers.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text("还没有收藏的表情")
                        .font(.rowTitle)
                    Text("在对话里右键一张图片，选「添加到表情」，或者从文件添加")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: 8), count: Self.columns),
                              spacing: 8) {
                        ForEach(shelf.stickers) { sticker in
                            Button { send(sticker) } label: {
                                StickerThumb(file: chat.file(for: sticker.attachment))
                                    .frame(width: Self.cell, height: Self.cell)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(BellButtonStyle(radius: 8))
                            .accessibilityLabel("表情")
                            .contextMenu {
                                Button("从表情里删除", role: .destructive) {
                                    shelf.remove(sticker.sha256)
                                    chat.tidyAttachments()
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 296)
            }
            if let failure { InlineError(failure) }
        }
        .padding(12)
        .frame(width: CGFloat(Self.columns) * Self.cell + CGFloat(Self.columns - 1) * 8 + 24)
    }

    private func pick() {
        let picker = NSOpenPanel()
        picker.title = "选择做成表情的图片"
        picker.prompt = "添加"
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        presentOpenPanel(picker) { urls in
            let pictures = ChatPaste.images(urls)
            Task {
                failure = nil
                for picture in pictures {
                    do {
                        try await shelf.add(picture)
                    } catch {
                        failure = "有图片没能做成表情：\(error.localizedDescription)"
                    }
                }
            }
        }
    }
}

/// A sticker's first frame, small, for the picker.
struct StickerThumb: View {
    let file: URL?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BellLayout.insetFill)
            }
        }
        .padding(4)
        .task(id: file) {
            guard let file else { return }
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let thumbnail = ChatImages.thumbnail(file, edge: 128) else { return nil }
                return NSBitmapImageRep(cgImage: thumbnail).representation(using: .png, properties: [:])
            }.value
            image = data.flatMap(NSImage.init(data:))
        }
    }
}
