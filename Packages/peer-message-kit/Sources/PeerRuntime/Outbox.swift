import Foundation
import PeerWire

/// A message waiting for its receiver in the core's outbox: it goes under the same id
/// whenever the device comes back.
public struct PeerQueued: Sendable, Equatable, Identifiable {
    public let id: String
    public let deviceID: String
    public let kind: PeerKindName
    public let attachments: [PeerAttachment]
    public let queuedAt: Date
}

/// How `Messenger.post` went.
public enum PeerPostOutcome: Sendable, Equatable {
    /// The receiver kept it.
    case delivered
    /// The receiver is away: it goes once they are back, and the kind's `onSettled` hears how.
    case queued
}
