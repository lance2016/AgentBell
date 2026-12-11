import AppKit
import BellUI
import PeerChat
import PeerWire
import SwiftUI
import UniformTypeIdentifiers

/// A picture or sticker in a conversation, at its own shape within a box: a picture up to
/// 280 points, a sticker up to 140. A stranger's waits folded until the user asks.
struct ChatPicture: View {
    let attachment: PeerAttachment
    let file: URL?
    let folded: Bool
    let reveal: () -> Void

    static let pictureBox: CGFloat = 280
    static let stickerBox: CGFloat = 140

    @State private var image: NSImage?

    private var sticker: Bool { attachment.role == ChatContent.Kind.sticker.rawValue }

    /// Its shape, fitted in the box; a square until its size is known.
    private var size: CGSize {
        let box = sticker ? Self.stickerBox : Self.pictureBox
        guard let width = attachment.width, let height = attachment.height, width > 0, height > 0 else {
            return CGSize(width: box, height: box)
        }
        let scale = min(box / CGFloat(max(width, height)), 1)
        let fitted = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        // A long thin strip still gets a size you can see and click.
        return CGSize(width: max(fitted.width, 48), height: max(fitted.height, 48))
    }

    var body: some View {
        Group {
            if folded {
                Button(action: reveal) {
                    placeholder(symbol: "photo", text: sticker ? "表情已收起，点一下显示" : "图片已收起，点一下显示")
                }
                .buttonStyle(.plain)
                .help("还没给对方发过消息，对方发来的图片先收起来")
            } else if file == nil {
                placeholder(symbol: "photo.badge.exclamationmark", text: "图片已不在这台 Mac 上")
            } else if let image {
                AnimatedImage(image: image)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: sticker ? 0 : 12, style: .continuous))
                    .overlay {
                        if !sticker {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(BellLayout.hairline.opacity(0.6), lineWidth: 0.5)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                    .help("点一下用「预览」打开")
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(BellLayout.insetFill)
                    .frame(width: size.width, height: size.height)
            }
        }
        .task(id: folded ? nil : file) { await load() }
        .accessibilityLabel(sticker ? "表情" : "图片")
    }

    private func placeholder(symbol: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(12)
        .frame(width: min(size.width, 200).clamped(to: 160...200), height: 96)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// A moving GIF is shown whole so it moves; anything else as a copy the size it shows.
    private func load() async {
        guard let file else { return }
        let animated = attachment.mime == "image/gif"
        let edge = Int((sticker ? Self.stickerBox : Self.pictureBox) * 2)
        let loaded = await Task.detached(priority: .userInitiated) { () -> Data? in
            if animated { return try? Data(contentsOf: file) }
            guard let thumbnail = ChatImages.thumbnail(file, edge: edge) else { return nil }
            return NSBitmapImageRep(cgImage: thumbnail).representation(using: .png, properties: [:])
        }.value
        image = loaded.flatMap(NSImage.init(data:))
    }

    /// Opens a copy, named for its type, in the app that shows pictures.
    private func open() {
        guard let copy = ChatPictureFile.namedCopy(of: attachment, at: file) else { return }
        NSWorkspace.shared.open(copy)
    }
}

/// Copies of kept pictures with a file name another app understands.
enum ChatPictureFile {
    static func namedCopy(of attachment: PeerAttachment, at file: URL?) -> URL? {
        guard let file else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LUMO Pictures", isDirectory: true)
        let copy = folder.appendingPathComponent(attachment.sha256.prefix(16) + "." + ChatImages.fileExtension(attachment.mime))
        if !FileManager.default.fileExists(atPath: copy.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil else { return nil }
        }
        return copy
    }

    static func copyToPasteboard(_ attachment: PeerAttachment, at file: URL?) {
        guard let file, let image = NSImage(contentsOf: file) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }
}

/// An image view that plays a GIF, which SwiftUI's `Image` does not.
struct AnimatedImage: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

/// Pictures the user brings in: from files, or from the pasteboard.
enum ChatPaste {
    static let maxAtOnce = 9

    private static var imageFiles: [NSPasteboard.ReadingOptionKey: Any] { [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ] }

    /// Whether ⌘V would bring a picture rather than words.
    static func hasImage(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: imageFiles) { return true }
        let types = pasteboard.types ?? []
        return !types.contains(.string) && (types.contains(.png) || types.contains(.tiff))
    }

    static func images(_ pasteboard: NSPasteboard) -> [Data] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: imageFiles) as? [URL], !urls.isEmpty {
            return images(urls)
        }
        if let png = pasteboard.data(forType: .png) { return [png] }
        if let tiff = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return [png]
        }
        return []
    }

    /// Dropped or picked files: the pictures it can read as such, and everything else to go
    /// as files.
    static func split(_ urls: [URL]) -> (images: [Data], files: [URL]) {
        var images: [Data] = []
        var files: [URL] = []
        for url in urls {
            let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
            if type?.conforms(to: .image) == true, let data = try? Data(contentsOf: url), ChatImages.mime(of: data) != nil {
                images.append(data)
            } else {
                files.append(url)
            }
        }
        return (images, files)
    }

    /// Why a file cannot go, found before it waits to be sent: a folder, nothing in it, or
    /// too large. `ChatFiles.keep` checks the same when it is sent.
    static func problem(with url: URL) -> ChatFiles.Failure? {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true { return .folder }
        guard let size = values?.fileSize else { return .unreadable }
        if size == 0 { return .empty }
        return size > ChatFiles.maxBytes ? .tooLarge(size) : nil
    }

    static func images(_ urls: [URL]) -> [Data] {
        urls.prefix(maxAtOnce).compactMap { url in
            guard let data = try? Data(contentsOf: url), ChatImages.mime(of: data) != nil else { return nil }
            return data
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
