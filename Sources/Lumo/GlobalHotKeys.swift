import AppKit
import BellCore
import BellSupport
import Carbon.HIToolbox
import Observation

/// The system-wide shortcuts set in Settings › 通用. Carbon's hot keys need no
/// accessibility permission, unlike watching every key press.
@MainActor
@Observable
final class GlobalHotKeys {
    static let shared = GlobalHotKeys()

    /// Shortcuts macOS would not register, most likely held by another app.
    private(set) var taken: Set<Shortcut> = []

    @ObservationIgnored var onPress: ((Shortcut) -> Void)?
    @ObservationIgnored private var bindings = HotKeyRegistrationTable<EventHotKeyRef>()
    @ObservationIgnored private var handler: EventHandlerRef?
    /// Keep successful Carbon registrations while recording. Their events go to
    /// this receiver instead of triggering a command, so Escape cannot lose a key.
    @ObservationIgnored private var recording: (id: UUID, windowNumber: Int, receive: (HotKey) -> Void)?
    @ObservationIgnored private let log = AppLog("shortcuts")

    nonisolated private static let signature: OSType = 0x4167_426C // "AgBl"

    static func key(for shortcut: Shortcut) -> HotKey? {
        HotKey.stored(UserDefaults.standard.data(forKey: shortcut.defaultsKey), default: shortcut.defaultKey)
    }

    static func set(_ key: HotKey?, for shortcut: Shortcut) {
        UserDefaults.standard.set(HotKey.encoded(key), forKey: shortcut.defaultsKey)
    }

    /// Re-attempt an unavailable key when Settings asks to retry. Active bindings
    /// are unchanged if the OS still cannot accept a replacement.
    func apply() {
        installHandler()
        for shortcut in Shortcut.allCases {
            let status = register(Self.key(for: shortcut), for: shortcut)
            if status == noErr {
                taken.remove(shortcut)
            } else {
                if taken.insert(shortcut).inserted {
                    log.error("registering \(shortcut.rawValue) failed: \(status)")
                }
            }
        }
    }

    func activeKey(for shortcut: Shortcut) -> HotKey? { bindings.key(for: shortcut) }

    enum Assignment: Equatable {
        case saved
        case sameAs(Shortcut)
        case unavailable
    }

    /// Persist a candidate only after macOS accepts it. Register the new key
    /// first, using a second Carbon slot, then unregister the previous key.
    func assign(_ key: HotKey?, for shortcut: Shortcut, restoreDefault: Bool = false) -> Assignment {
        if let key, let same = Shortcut.allCases.first(where: {
            $0 != shortcut && Self.key(for: $0)?.sameStroke(as: key) == true
        }) { return .sameAs(same) }
        guard register(key, for: shortcut) == noErr else { return .unavailable }
        taken.remove(shortcut)
        if restoreDefault {
            UserDefaults.standard.removeObject(forKey: shortcut.defaultsKey)
        } else {
            Self.set(key, for: shortcut)
        }
        return .saved
    }

    func beginRecording(in windowNumber: Int, receive: @escaping (HotKey) -> Void) -> UUID? {
        guard recording == nil else { return nil }
        let id = UUID()
        recording = (id, windowNumber, receive)
        return id
    }

    func finishRecording(_ id: UUID) {
        if recording?.id == id { recording = nil }
    }

    private func register(_ key: HotKey?, for shortcut: Shortcut) -> OSStatus {
        guard handler != nil || key == nil else { return OSStatus(eventNotHandledErr) }
        return bindings.replace(key, for: shortcut) { wanted, slot in
            let id = EventHotKeyID(signature: Self.signature, id: slot)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(wanted.keyCode, wanted.modifiers, id,
                                             GetApplicationEventTarget(), 0, &ref)
            return (status == noErr && ref == nil ? OSStatus(eventNotHandledErr) : status, ref)
        } unregister: { ref in
            _ = UnregisterEventHotKey(ref)
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr, id.signature == GlobalHotKeys.signature else { return OSStatus(eventNotHandledErr) }
            let slot = id.id
            // Carbon delivers hot keys on the main thread.
            MainActor.assumeIsolated { GlobalHotKeys.shared.pressed(slot: slot) }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    private func pressed(slot: UInt32) {
        guard let active = bindings.binding(forSlot: slot) else { return }
        if let recording, NSApp.isActive, NSApp.keyWindow?.windowNumber == recording.windowNumber {
            recording.receive(active.key)
            return
        }
        recording = nil
        onPress?(active.shortcut)
    }
}

extension HotKey {
    /// The key event Settings recorded, in Carbon's terms.
    init(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= HotKey.command }
        if flags.contains(.shift) { modifiers |= HotKey.shift }
        if flags.contains(.option) { modifiers |= HotKey.option }
        if flags.contains(.control) { modifiers |= HotKey.control }
        let code = UInt32(event.keyCode)
        self.init(keyCode: code, modifiers: modifiers,
                  key: HotKey.keyName(keyCode: code, characters: event.charactersIgnoringModifiers))
    }
}
