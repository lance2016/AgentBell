import CoreGraphics
import Foundation
import ImageIO
import PeerRuntime
import PeerTransport
import PeerWire
import Testing
import UniformTypeIdentifiers
@testable import PeerChat

/// A picture drawn here: a colour field, opaque or see-through, with optional metadata.
func picture(width: Int, height: Int, type: UTType = .png, alpha: Bool = false,
             properties: [CFString: Any] = [:]) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue
                                             : CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.4, alpha: alpha ? 0.5 : 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

func properties(of data: Data) -> [CFString: Any] {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
    return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
}

struct ImageTests {
    @Test func formatsAreReadFromTheirBytes() throws {
        #expect(ChatImages.mime(of: try picture(width: 4, height: 4)) == "image/png")
        #expect(ChatImages.mime(of: try picture(width: 4, height: 4, type: .jpeg)) == "image/jpeg")
        #expect(ChatImages.mime(of: try picture(width: 4, height: 4, type: .gif)) == "image/gif")
        #expect(ChatImages.mime(of: Data("RIFF\0\0\0\0WEBPVP8 ".utf8)) == "image/webp")
        #expect(ChatImages.mime(of: Data("<svg></svg>".utf8)) == nil)
        #expect(throws: ChatImages.Failure.notAnImage) { try ChatImages.prepare(Data("not a picture".utf8)) }
    }

    @Test func wherePhotosWereTakenDoesNotGoOut() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 22.5,
                                                                   kCGImagePropertyGPSLatitudeRef: "N"]]
        let photo = try picture(width: 64, height: 48, type: .jpeg, properties: gps)
        #expect(properties(of: photo)[kCGImagePropertyGPSDictionary] != nil)
        let prepared = try ChatImages.prepare(photo)
        #expect(properties(of: prepared.data)[kCGImagePropertyGPSDictionary] == nil)
        #expect(prepared.mime == "image/jpeg" && prepared.width == 64 && prepared.height == 48)
    }

    @Test func largePicturesAreMadeSmallerUnlessTheOriginalIsAsked() throws {
        let large = try picture(width: 5000, height: 2000)
        let reduced = try ChatImages.prepare(large)
        #expect(reduced.width == 4096 && reduced.height == 1638)
        // Opaque and made smaller: a photo, so JPEG.
        #expect(reduced.mime == "image/jpeg")
        let original = try ChatImages.prepare(large, original: true)
        #expect(original.width == 5000 && original.mime == "image/png")
        // See-through stays PNG even made smaller.
        let clear = try ChatImages.prepare(try picture(width: 5000, height: 100, alpha: true))
        #expect(clear.mime == "image/png" && clear.width == 4096)
    }

    @Test func stickersAreBroughtDownToTheirEdge() throws {
        let sticker = try ChatImages.prepareSticker(try picture(width: 1024, height: 800, alpha: true))
        #expect(sticker.width == 512 && sticker.mime == "image/png")
        let small = try ChatImages.prepareSticker(try picture(width: 120, height: 120))
        #expect(small.width == 120)
    }

    @Test func anArrivedFileMustBeThePictureItsAttachmentSays() throws {
        let folder = folder("check")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = try picture(width: 8, height: 8)
        let file = folder.appendingPathComponent("a")
        try png.write(to: file)
        let digest = String(repeating: "a", count: 64)
        try ChatImages.check(file, as: PeerAttachment(sha256: digest, size: png.count, mime: "image/png", role: "image"))
        #expect(throws: ChatImages.Failure.notAnImage) {
            try ChatImages.check(file, as: PeerAttachment(sha256: digest, size: png.count, mime: "image/jpeg", role: "image"))
        }
        try Data("<html>".utf8).write(to: file)
        #expect(throws: ChatImages.Failure.notAnImage) {
            try ChatImages.check(file, as: PeerAttachment(sha256: digest, size: 6, mime: "image/png", role: "image"))
        }
        #expect(throws: ChatImages.Failure.tooLarge(3 << 20, limit: ChatImages.maxStickerBytes)) {
            try ChatImages.check(file, as: PeerAttachment(sha256: digest, size: 3 << 20, mime: "image/png", role: "sticker"))
        }
    }
}

@MainActor
struct ImageExchangeTests {
    @Test func aPictureArrivesWholeAndIsShownFromTheReceiversStore() async throws {
        let theirs = messenger()
        let them = ChatCenter(messenger: theirs, root: folder("their-chat"))
        let target = try await ready(theirs)
        defer { theirs.stop() }

        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }
        let photo = try picture(width: 900, height: 600, type: .jpeg)
        try await me.send(image: photo, to: target)
        try await settle(seconds: 5) { me.conversations.first?.last?.delivery == .sent }
        #expect(me.conversations.first?.last?.delivery == .sent)
        #expect(me.progress.isEmpty)

        let arrived = try #require(them.conversations.first?.last)
        #expect(arrived.content.kind == .image)
        let attachment = try #require(arrived.content.attachment)
        #expect(attachment.width == 900 && attachment.height == 600 && attachment.mime == "image/jpeg")
        let file = try #require(them.file(for: attachment))
        #expect(ChatImages.mime(of: try Data(contentsOf: file)) == "image/jpeg")
        // A stranger's picture starts folded on their side.
        #expect(them.conversations.first?.trusted == false)
    }

    @Test func aColleagueWhoTakesNoPicturesIsToldBeforeAnythingGoes() async throws {
        let theirs = messenger()
        theirs.register(ChatText.self) { _ in }
        let target = try await ready(theirs)
        defer { theirs.stop() }
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }
        try await me.send(image: try picture(width: 10, height: 10), to: target)
        try await settle { me.conversations.first?.last?.delivery == .failed }
        #expect(me.conversations.first?.last?.failure == PeerError.outdatedReceiver.localizedDescription)
        #expect(mine.queued.isEmpty)
    }
}

@MainActor
struct StickerTests {
    private func shelf() -> (StickerShelf, PeerBlobStore, URL) {
        let root = folder("stickers")
        let blobs = PeerBlobStore(root: root.appendingPathComponent("attachments"))
        return (StickerShelf(root: root.appendingPathComponent("Stickers"), blobs: blobs), blobs, root)
    }

    @Test func aPictureBecomesAStickerOnceAndReadsBack() async throws {
        let (shelf, blobs, root) = shelf()
        let first = try await shelf.add(try picture(width: 900, height: 600, alpha: true))
        #expect(first.width == 512 && first.mime == "image/png" && blobs.contains(first.sha256))
        let second = try await shelf.add(try picture(width: 64, height: 64))
        #expect(shelf.stickers.map(\.id) == [second.id, first.id])
        // The same again moves to the front instead of doubling.
        _ = try await shelf.add(try picture(width: 900, height: 600, alpha: true))
        #expect(shelf.stickers.map(\.id) == [first.id, second.id])
        let reloaded = StickerShelf(root: root.appendingPathComponent("Stickers"), blobs: blobs)
        reloaded.load()
        #expect(reloaded.stickers.map(\.attachment) == shelf.stickers.map(\.attachment))
        #expect(reloaded.inUse == [first.sha256, second.sha256])
        shelf.remove(first.sha256)
        #expect(!shelf.contains(first.sha256))
    }

    @Test func aStickerFromAChatSharesItsFile() async throws {
        let (shelf, blobs, _) = shelf()
        let data = try picture(width: 120, height: 100)
        let sha = try blobs.put(data)
        let received = PeerAttachment(sha256: sha, size: data.count, mime: "image/png", role: "sticker", width: 120, height: 100)
        let sticker = try await shelf.add(received)
        #expect(sticker.sha256 == sha && sticker.attachment.role == "sticker")
        // A picture is made a sticker: a new, smaller file.
        let photo = try picture(width: 2000, height: 1000)
        let photoSHA = try blobs.put(photo)
        let fromPhoto = try await shelf.add(PeerAttachment(sha256: photoSHA, size: photo.count, mime: "image/png",
                                                           role: "image", width: 2000, height: 1000))
        #expect(fromPhoto.sha256 != photoSHA && fromPhoto.width == 512)
    }
}
