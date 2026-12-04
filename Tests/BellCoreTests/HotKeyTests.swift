import Foundation
import Testing
@testable import BellCore

struct HotKeyTests {
    @Test func labelListsModifiersInMenuOrder() {
        let key = HotKey(keyCode: 0x26, modifiers: HotKey.command | HotKey.shift | HotKey.control | HotKey.option, key: "J")
        #expect(key.label == "⌃⌥⇧⌘J")
        #expect(Shortcut.jumpToWaiting.defaultKey?.label == "⌃⌥⌘J")
    }

    @Test func theBubbleAndMeetingShortcutsStartUnset() {
        #expect(Shortcut.dismissBubble.defaultKey == nil)
        #expect(Shortcut.toggleMeeting.defaultKey == nil)
        // Nothing stored means the default: still unset.
        #expect(HotKey.stored(nil, default: Shortcut.toggleMeeting.defaultKey) == nil)
        let own = HotKey(keyCode: 0x2E, modifiers: HotKey.control | HotKey.option, key: "M")
        #expect(HotKey.stored(HotKey.encoded(own), default: nil) == own)
    }

    @Test func shortcutsEveryAppReliesOnAreReserved() {
        let command = HotKey.command
        for code: UInt32 in [0x08, 0x09, 0x07, 0x06, 0x00, 0x0C, 0x0D, 0x04, 0x2E, 0x2B] {
            #expect(HotKey(keyCode: code, modifiers: command, key: "x").isReserved)
        }
        // ⌘Tab and ⌘Space, with other modifiers too.
        #expect(HotKey(keyCode: 0x30, modifiers: command, key: "⇥").isReserved)
        #expect(HotKey(keyCode: 0x31, modifiers: command | HotKey.option, key: "空格").isReserved)
        // The same letters with more modifiers, or without ⌘, are free.
        #expect(!HotKey(keyCode: 0x08, modifiers: command | HotKey.option | HotKey.control, key: "C").isReserved)
        #expect(!HotKey(keyCode: 0x0C, modifiers: HotKey.control | HotKey.option, key: "Q").isReserved)
        #expect(!HotKey(keyCode: 0x26, modifiers: command, key: "J").isReserved)
    }

    @Test func keyNames() {
        #expect(HotKey.keyName(keyCode: 0x26, characters: "j") == "J")
        #expect(HotKey.keyName(keyCode: 0x31, characters: " ") == "空格")
        #expect(HotKey.keyName(keyCode: 0x7A, characters: "\u{F704}") == "F1")
        // A key that types nothing printable and has no name of its own.
        #expect(HotKey.keyName(keyCode: 0x72, characters: "\u{F746}") == "键 114")
    }

    @Test func shiftAloneIsNotUsable() {
        #expect(!HotKey(keyCode: 0, modifiers: HotKey.shift, key: "A").isUsable)
        #expect(!HotKey(keyCode: 0, modifiers: 0, key: "A").isUsable)
        #expect(HotKey(keyCode: 0, modifiers: HotKey.option, key: "A").isUsable)
    }

    @Test func storedValueMeansDefaultOffOrOwnKey() {
        let fallback = Shortcut.openPanel.defaultKey
        #expect(HotKey.stored(nil, default: fallback) == fallback)
        #expect(HotKey.stored(Data(), default: fallback) == nil)
        #expect(HotKey.stored(Data("junk".utf8), default: fallback) == fallback)
        let own = HotKey(keyCode: 0x01, modifiers: HotKey.command | HotKey.option, key: "S")
        #expect(HotKey.stored(HotKey.encoded(own), default: fallback) == own)
        #expect(HotKey.encoded(nil).isEmpty)
    }
}
