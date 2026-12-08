import Foundation
import PeerWire

/// Who this copy is on the network, kept in user defaults under `prefix`: whether it
/// takes messages, its name and avatar, its device id and signing key, the keys other
/// devices first came with, and whom it does not take from. The name starts random, so
/// nothing on the network names the person unasked.
///
/// The signing key sits in user defaults beside the device id, not in the keychain: it
/// only tells this Mac's messages from a stranger's on the network, and the keychain would
/// ask again after every update of an app signed without a developer account.
public final class PeerIdentity: @unchecked Sendable {
    public let prefix: String
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(prefix: String, defaults: UserDefaults = .standard) {
        self.prefix = prefix
        self.defaults = defaults
    }

    /// `prefix.suffix`, for settings views that bind to the same keys.
    public func key(_ suffix: Suffix) -> String { "\(prefix).\(suffix.rawValue)" }

    public enum Suffix: String {
        /// Defaults to on.
        case enabled
        /// Empty for the random name.
        case displayName
        /// Made up once, such as 认真的水獭: the name until the user picks one.
        case randomName
        /// One emoji; made up with the random name.
        case avatar
        case deviceID
        /// Device ids whose messages are turned down.
        case blocked
        /// This device's signing key.
        case signingKey
        /// The public key each other device first signed with, by device id.
        case knownKeys
    }

    public var isEnabled: Bool { defaults.object(forKey: key(.enabled)) as? Bool ?? true }

    public var displayName: String {
        let saved = defaults.string(forKey: key(.displayName))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultName : saved
    }

    /// Random until the user picks a name.
    public var defaultName: String {
        if let name = defaults.string(forKey: key(.randomName)), !name.isEmpty { return name }
        return rerollRandomName()
    }

    public var avatar: String {
        if let saved = defaults.string(forKey: key(.avatar)).flatMap(PeerProfile.avatar) { return saved }
        let made = PeerProfile.randomIdentity().avatar
        defaults.set(made, forKey: key(.avatar))
        return made
    }

    /// A new random name, with the avatar that goes with it.
    @discardableResult
    public func rerollRandomName() -> String {
        let identity = PeerProfile.randomIdentity()
        defaults.set(identity.name, forKey: key(.randomName))
        defaults.set(identity.avatar, forKey: key(.avatar))
        return identity.name
    }

    /// Made once and kept: it tells this copy apart from the others.
    public var deviceID: String {
        if let id = defaults.string(forKey: key(.deviceID)), !id.isEmpty { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: key(.deviceID))
        return id
    }

    /// Made once and kept, like the device id.
    public var signer: PeerSigner {
        lock.withLock {
            if let saved = defaults.data(forKey: key(.signingKey)), let signer = try? PeerSigner(rawRepresentation: saved) {
                return signer
            }
            let signer = PeerSigner()
            defaults.set(signer.rawRepresentation, forKey: key(.signingKey))
            return signer
        }
    }

    /// Whether `publicKey` is the key `deviceID` signs with: the first key a device comes
    /// with is kept, and from then on only that one is taken.
    public func trust(_ publicKey: String, for deviceID: String) -> Bool {
        lock.withLock {
            var known = defaults.dictionary(forKey: key(.knownKeys)) as? [String: String] ?? [:]
            if let kept = known[deviceID] { return kept == publicKey }
            known[deviceID] = publicKey
            defaults.set(known, forKey: key(.knownKeys))
            return true
        }
    }

    /// The key kept for a device, if any.
    public func knownKey(of deviceID: String) -> String? {
        (defaults.dictionary(forKey: key(.knownKeys)) as? [String: String])?[deviceID]
    }

    /// Forgets the key kept for a device, so the next one it comes with is taken: for a
    /// colleague who moved their settings to a new Mac.
    public func forgetKey(of deviceID: String) {
        lock.withLock {
            var known = defaults.dictionary(forKey: key(.knownKeys)) as? [String: String] ?? [:]
            known[deviceID] = nil
            defaults.set(known, forKey: key(.knownKeys))
        }
    }

    public var blocked: Set<String> { Set(defaults.stringArray(forKey: key(.blocked)) ?? []) }

    public func setBlocked(_ deviceID: String, _ blocked: Bool) {
        var all = self.blocked
        if blocked { all.insert(deviceID) } else { all.remove(deviceID) }
        defaults.set(all.sorted(), forKey: key(.blocked))
    }
}
