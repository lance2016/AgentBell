import BellCore

extension HotKey {
    func sameStroke(as other: HotKey) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }
}

/// Two Carbon slots per action let a new binding succeed before the old one is
/// removed. Failed registration/disabling choices never clobber a live binding.
struct HotKeyRegistrationTable<Reference> {
    private struct Binding {
        var key: HotKey
        let ref: Reference
        let slot: UInt32
    }
    private var active: [Shortcut: Binding] = [:]

    func key(for shortcut: Shortcut) -> HotKey? { active[shortcut]?.key }

    func binding(forSlot slot: UInt32) -> (shortcut: Shortcut, key: HotKey)? {
        active.first { $0.value.slot == slot }.map { ($0.key, $0.value.key) }
    }

    mutating func replace(
        _ key: HotKey?, for shortcut: Shortcut,
        register: (HotKey, UInt32) -> (Int32, Reference?),
        unregister: (Reference) -> Void
    ) -> Int32 {
        let previous = active[shortcut]
        guard let key else {
            if let previous { unregister(previous.ref) }
            active[shortcut] = nil
            return 0
        }
        if let previous, previous.key.sameStroke(as: key) {
            active[shortcut]?.key = key
            return 0
        }
        guard let index = Shortcut.allCases.firstIndex(of: shortcut) else { return -1 }
        let firstSlot = UInt32(index * 2 + 1)
        let slot = previous?.slot == firstSlot ? firstSlot + 1 : firstSlot
        let (status, received) = register(key, slot)
        guard status == 0, let ref = received else { return status == 0 ? -1 : status }
        active[shortcut] = Binding(key: key, ref: ref, slot: slot)
        if let previous { unregister(previous.ref) }
        return 0
    }
}
