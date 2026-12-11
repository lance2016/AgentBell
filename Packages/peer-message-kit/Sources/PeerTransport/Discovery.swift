import Foundation
import Network
import PeerWire

/// TXT keys on the network that are not an app's own.
public enum PeerAdvert {
    /// What the person is doing; absent for plain online.
    public static let presenceKey = "st"
}

/// A copy on the network with receiving on.
public struct PeerEndpoint: Sendable, Equatable, Identifiable {
    public let name: String
    public let deviceID: String
    /// Their avatar emoji, when they have one.
    public let avatar: String?
    /// Their protocol level: 1 when they do not say.
    public let level: Int
    /// Nil for plain online.
    public let presence: PeerPresence?
    /// Their app's own TXT entries.
    public let extras: [String: String]
    public let endpoint: NWEndpoint
    public var id: String { deviceID }

    public init(name: String, deviceID: String, avatar: String? = nil, level: Int = 1, presence: PeerPresence? = nil,
                extras: [String: String] = [:], endpoint: NWEndpoint) {
        self.name = name
        self.deviceID = deviceID
        self.avatar = avatar
        self.level = level
        self.presence = presence
        self.extras = extras
        self.endpoint = endpoint
    }

    /// The name, with the start of its device id after it when another colleague has
    /// the same name.
    public func title(among peers: [PeerEndpoint]) -> String {
        guard peers.contains(where: { $0.id != id && $0.name == name }) else { return name }
        return "\(name)（#\(deviceID.prefix(4))）"
    }

    /// The avatar, then the title.
    public func label(among peers: [PeerEndpoint]) -> String {
        [avatar, title(among: peers)].compactMap { $0 }.joined(separator: " ")
    }
}
