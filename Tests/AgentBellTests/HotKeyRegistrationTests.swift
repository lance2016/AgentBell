import BellCore
import Testing
@testable import AgentBell

struct HotKeyRegistrationTests {
    @Test func collisionPreservesTheEarlierHandleUntilReplacementSucceeds() throws {
        var table = HotKeyRegistrationTable<Int>()
        let previous = try #require(Shortcut.openPanel.defaultKey)
        let candidate = HotKey(keyCode: 0x00, modifiers: HotKey.command, key: "A")
        var registered: [UInt32] = []
        var removed: [Int] = []
        var outcome: (Int32, Int?) = (0, 100)

        func register(_ key: HotKey, slot: UInt32) -> (Int32, Int?) {
            registered.append(slot)
            return outcome
        }
        func unregister(_ ref: Int) { removed.append(ref) }

        #expect(table.replace(previous, for: .openPanel, register: register, unregister: unregister) == 0)
        let oldSlot = registered[0]
        outcome = (-9878, nil)
        #expect(table.replace(candidate, for: .openPanel, register: register, unregister: unregister) == -9878)
        #expect(table.binding(forSlot: oldSlot)?.key == previous)
        #expect(table.key(for: .openPanel) == previous)
        #expect(removed.isEmpty)

        outcome = (0, 200)
        #expect(table.replace(candidate, for: .openPanel, register: register, unregister: unregister) == 0)
        let newSlot = registered[2]
        #expect(newSlot != oldSlot)
        #expect(table.binding(forSlot: oldSlot) == nil)
        #expect(table.binding(forSlot: newSlot)?.key == candidate)
        #expect(removed == [100])

        #expect(table.replace(nil, for: .openPanel, register: register, unregister: unregister) == 0)
        #expect(table.key(for: .openPanel) == nil)
        #expect(removed == [100, 200])
    }

    @Test func identicalPhysicalStrokeIsNotRegisteredAgain() throws {
        var table = HotKeyRegistrationTable<Int>()
        let original = try #require(Shortcut.jumpToWaiting.defaultKey)
        let renamed = HotKey(keyCode: original.keyCode, modifiers: original.modifiers, key: "Ｊ")
        #expect(table.replace(original, for: .jumpToWaiting, register: { _, _ in (0, 100) },
                              unregister: { _ in Issue.record("must not unregister") }) == 0)
        #expect(table.replace(renamed, for: .jumpToWaiting, register: { _, _ in
            Issue.record("must not re-register the same stroke")
            return (-1, nil)
        }, unregister: { _ in Issue.record("must not unregister") }) == 0)
        #expect(table.key(for: .jumpToWaiting) == renamed)
    }

    @Test func newShortcutsTakeTheirOwnSlots() {
        var table = HotKeyRegistrationTable<Int>()
        var slots: [UInt32] = []
        let key = HotKey(keyCode: 0x2E, modifiers: HotKey.control | HotKey.option, key: "M")
        for shortcut in Shortcut.allCases {
            _ = table.replace(key, for: shortcut, register: { _, slot in
                slots.append(slot)
                return (0, Int(slot))
            }, unregister: { _ in })
        }
        #expect(Set(slots).count == Shortcut.allCases.count)
        #expect(table.binding(forSlot: slots[2])?.shortcut == .dismissBubble)
        #expect(table.binding(forSlot: slots[3])?.shortcut == .toggleMeeting)
    }
}
