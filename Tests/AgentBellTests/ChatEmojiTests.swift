import Testing
@testable import AgentBell

struct ChatEmojiTests {
    @Test func everyEmojiInTheCatalogIsOneEmojiAndAppearsOnce() {
        let all = ChatEmoji.groups.flatMap(\.emoji)
        #expect(all.count > 300)
        #expect(Set(all).count == all.count)
        for emoji in all {
            #expect(emoji.count == 1, "\(emoji) is more than one character")
            #expect(ChatEmoji.isEmoji(Character(emoji)), "\(emoji) does not draw as emoji")
        }
    }

    @Test func aPickedEmojiMovesToTheFrontOnceAndTheRowStaysShort() {
        var recent: [String] = []
        for emoji in ChatEmoji.groups[0].emoji.prefix(ChatEmoji.recentLimit + 5) {
            recent = ChatEmoji.recent(emoji, before: recent)
        }
        #expect(recent.count == ChatEmoji.recentLimit)
        let again = recent[5]
        let after = ChatEmoji.recent(again, before: recent)
        #expect(after.first == again)
        #expect(after.filter { $0 == again }.count == 1)
        #expect(after.count == ChatEmoji.recentLimit)
    }

    @Test func recentEmojiSurviveBeingStored() {
        let recent = ["👍", "❤️", "🧑‍💻", "😂"]
        #expect(ChatEmoji.decode(ChatEmoji.encode(recent)) == recent)
        #expect(ChatEmoji.decode("").isEmpty)
    }

    @Test(arguments: ["👍", "😂😂", " ❤️ 🎉 👍 ", "🧑‍💻", "👍🏽", "1️⃣"])
    func aFewEmojiAloneShowBig(text: String) {
        #expect(ChatEmoji.isBig(text))
    }

    @Test(arguments: ["", "  ", "好的👍", "👍👍👍👍", "1", "#", "ok", "©"])
    func wordsOrManyEmojiStayInABubble(text: String) {
        #expect(!ChatEmoji.isBig(text))
    }
}
