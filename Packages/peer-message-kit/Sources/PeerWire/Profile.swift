import Foundation

/// How a copy shows itself on the local network. Nothing in it names the person unless
/// they choose to: the name starts random and the avatar is an emoji.
public enum PeerProfile {
    public static let adjectives = ["认真的", "安静的", "勤快的", "机灵的", "淡定的", "靠谱的", "细心的", "乐观的",
                             "专注的", "温和的", "敏捷的", "沉稳的", "好奇的", "爽快的", "耐心的", "利落的"]
    public static let animals = [("水獭", "🦦"), ("柴犬", "🐕"), ("橘猫", "🐈"), ("企鹅", "🐧"), ("考拉", "🐨"), ("松鼠", "🐿️"),
                          ("海豹", "🦭"), ("刺猬", "🦔"), ("熊猫", "🐼"), ("狐狸", "🦊"), ("兔子", "🐰"), ("猫头鹰", "🦉"),
                          ("海豚", "🐬"), ("小鹿", "🦌"), ("仓鼠", "🐹"), ("树懒", "🦥")]

    /// The emoji offered in Settings; any other single emoji works too.
    public static let presetAvatars = animals.map(\.1) + ["🐙", "🦄", "🐳", "🦜", "🐝", "🐢", "🌵", "🍊"]

    /// Such as 认真的水獭 with 🦦.
    public static func randomIdentity<G: RandomNumberGenerator>(using generator: inout G) -> (name: String, avatar: String) {
        let animal = animals.randomElement(using: &generator)!
        return (adjectives.randomElement(using: &generator)! + animal.0, animal.1)
    }

    public static func randomIdentity() -> (name: String, avatar: String) {
        var generator = SystemRandomNumberGenerator()
        return randomIdentity(using: &generator)
    }

    /// Whether the user chose their own name or avatar rather than keeping the random
    /// pair, so a new random one would throw their choice away. `name` is the one they
    /// set, empty when none.
    public static func isCustomized(name: String, randomName: String, avatar: String) -> Bool {
        if !name.isEmpty && name != randomName { return true }
        guard let animal = animals.first(where: { randomName.hasSuffix($0.0) }) else { return !avatar.isEmpty }
        return avatar != animal.1
    }

    /// The text when it is one emoji, else nil.
    public static func avatar(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, trimmed.utf8.count <= 32, let character = trimmed.first,
              character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0xFF })
        else { return nil }
        return trimmed
    }
}

/// What a colleague is doing, as their Bonjour record says: nothing for plain online.
/// Open, like `PeerRefusal`: an app adds its own, and one it does not know reads as online.
public struct PeerPresence: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public static let maxLength = 16
    public let rawValue: String

    /// Nil unless short ASCII letters, digits and dashes.
    public init?(rawValue: String) {
        guard !rawValue.isEmpty, rawValue.count <= Self.maxLength,
              rawValue.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") })
        else { return nil }
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// In a meeting: messages wait quietly.
    public static let meeting = PeerPresence(rawValue: "meeting")!
    /// Away from the Mac, such as with the screen locked.
    public static let away = PeerPresence(rawValue: "away")!
    /// Busy, by their own choice.
    public static let busy = PeerPresence(rawValue: "busy")!
}
