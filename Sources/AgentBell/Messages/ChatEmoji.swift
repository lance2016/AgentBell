import Foundation

/// The system emoji offered in the picker, the ones used lately, and whether a message is
/// only emoji. An emoji is plain text: it goes in a message as typed.
enum ChatEmoji {
    struct Group: Identifiable {
        let title: String
        let emoji: [String]
        var id: String { title }
    }

    /// Common emoji by kind, all shown by macOS 14.
    static let groups: [Group] = [
        Group(title: "笑脸与情绪", emoji: split("""
        😀😃😄😁😆😅🤣😂🙂🙃🫠😉😊😇🥰😍🤩😘😗😚😙🥲😋😛😜🤪😝🤑🤗🤭🫢🫣🤫🤔🫡🤐🤨😐😑😶🫥\
        😏😒🙄😬😮‍💨🤥😌😔😪🤤😴😷🤒🤕🤢🤮🤧🥵🥶🥴😵🤯🤠🥳🥸😎🤓🧐😕🫤😟🙁😮😯😲😳🥺🥹😦😧😨\
        😰😥😢😭😱😖😣😞😓😩😫🥱😤😡😠🤬😈👿💀💩🤡👻👽🤖😺😸😹😻😼😽🙀😿😾
        """)),
        Group(title: "手势与人物", emoji: split("""
        👋🤚🖐️✋🖖🫱🫲👌🤌🤏✌️🤞🫰🤟🤘🤙👈👉👆👇☝️🫵👍👎✊👊🤛🤜👏🙌🫶👐🤲🤝🙏✍️💪🦾\
        👀👁️👅👄🫦🧠🙋🙆🙅🤷🤦🙇💁🧑‍💻👨‍💻👩‍💻🧑‍🍳🏃🚶🧘💃🕺👯
        """)),
        Group(title: "爱心与符号", emoji: split("""
        ❤️🧡💛💚💙💜🖤🤍🤎💔❣️💕💞💓💗💖💘💝💯💢💥💫💦💨🕳️💬💭💤✨⭐🌟🔥🎉🎊\
        ✅❌⭕❗❓‼️⁉️⚠️🚫🆗🆒🆕🆘🔴🟠🟡🟢🔵🟣⚫⚪➕➖✖️➗♻️💲
        """)),
        Group(title: "动物与自然", emoji: split("""
        🐶🐱🐭🐹🐰🦊🐻🐼🐻‍❄️🐨🐯🦁🐮🐷🐸🐵🙈🙉🙊🐔🐧🐦🐤🦆🦅🦉🦇🐺🐗🐴🦄🐝🐛🦋🐌🐞🐢🐍🦖\
        🐙🦑🦀🐡🐠🐟🐬🐳🐋🦈🐊🐅🐆🦓🦍🐘🦒🐪🐑🐐🦌🐕🐈🐓🦃🦚🦜🌵🎄🌲🌳🌴🌱🌿🍀🍁🍂🍃\
        🌷🌹🥀🌺🌸🌼🌻🌞🌝🌛🌚🌙🌎☀️⛅🌧️⛈️❄️☃️⛄🌈☔💧🌊
        """)),
        Group(title: "食物与饮料", emoji: split("""
        🍏🍎🍐🍊🍋🍌🍉🍇🍓🫐🍈🍒🍑🥭🍍🥥🥝🍅🥑🥦🥬🥒🌶️🌽🥕🧄🧅🥔🍠🥐🍞🥖🧀🥚🍳🥞🧇🥓🍗🍖\
        🌭🍔🍟🍕🥪🌮🌯🥗🍝🍜🍲🍛🍣🍱🥟🍤🍙🍚🍘🍢🍡🍧🍨🍦🥧🧁🍰🎂🍮🍭🍬🍫🍿🍩🍪🥛☕🍵🧋🍺🍻🥂🍷🥃🍹
        """)),
        Group(title: "活动与物品", emoji: split("""
        ⚽🏀🏈⚾🎾🏐🏓🏸🥊🎯🎮🕹️🎲🧩🎨🎬🎤🎧🎵🎶🎸🎹🏆🥇🥈🥉🏅🎁🎈🎀🪄🧸\
        💻🖥️⌨️🖱️📱☎️🔋🔌💡🔦📷📹📺⏰⌛⏳📅📆📌📍📎✂️📝✏️🖊️📒📚📖🔖📦📮✉️📧🔒🔓🔑🔨🛠️⚙️🧪🧯🗑️\
        🚗🚕🚌🚀✈️🚲🛵🚄🏠🏢🏥🏖️⛰️🗺️🧳💰💸💳🧧🏮
        """)),
    ]

    /// The emoji in one line of the catalog, as the user sees them.
    private static func split(_ line: String) -> [String] {
        line.filter { !$0.isWhitespace }.map(String.init)
    }

    /// How many the 最近使用 row keeps.
    static let recentLimit = 24

    /// The ones used lately, newest first, with `emoji` put in front.
    static func recent(_ emoji: String, before recent: [String]) -> [String] {
        Array(([emoji] + recent.filter { $0 != emoji }).prefix(recentLimit))
    }

    /// Kept in the defaults as one line per emoji.
    static func decode(_ stored: String) -> [String] {
        stored.split(separator: "\n").map(String.init)
    }

    static func encode(_ recent: [String]) -> String {
        recent.joined(separator: "\n")
    }

    /// At most this many emoji alone in a message show big, without a bubble.
    static let bigUpTo = 3

    /// True when the text is one to three emoji and nothing else but spaces.
    static func isBig(_ text: String) -> Bool {
        let shown = text.filter { !$0.isWhitespace }
        return (1...bigUpTo).contains(shown.count) && shown.allSatisfy(isEmoji)
    }

    /// Drawn as a picture: shown as emoji on its own, or a sequence such as ❤️ or 👍🏽.
    /// A digit or # is emoji only with a keycap after it.
    static func isEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first, first.properties.isEmoji else { return false }
        return first.properties.isEmojiPresentation || character.unicodeScalars.count > 1
    }
}
