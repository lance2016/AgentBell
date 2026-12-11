import Foundation
import PeerTransport
import PeerWire

/// How much one sender may send in a day before the rest is turned down. Nobody pairs on
/// the network, so these keep one copy from filling another's disk or inbox.
public struct PeerLimits: Sendable, Equatable {
    public var messagesPerDay: Int
    public var bytesPerDay: Int64

    public init(messagesPerDay: Int = 500, bytesPerDay: Int64 = 1 << 30) {
        self.messagesPerDay = messagesPerDay
        self.bytesPerDay = bytesPerDay
    }
}

/// A message of kind `P` that arrived, with its attachments already held.
public struct PeerIncoming<P: PeerPayload>: Sendable {
    public let header: PeerHeader
    public let payload: P
    let blobs: PeerBlobStore

    public var attachments: [PeerAttachment] { header.attachments ?? [] }

    /// Where an attachment's file is kept.
    public func file(for attachment: PeerAttachment) -> URL? { blobs.url(for: attachment.sha256) }
}
