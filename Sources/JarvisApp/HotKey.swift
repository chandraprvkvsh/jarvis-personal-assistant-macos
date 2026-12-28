import Carbon
import Foundation

/// Global hold-to-talk key (default Control + Option + J) via Carbon. Needs no Accessibility permission (verified by the probe).
final class HotKey {
    nonisolated(unsafe) static var onPress: (() -> Void)?
    nonisolated(unsafe) static var onRelease: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Returns the OSStatus; 0 means registered. A key already taken by another app returns eventHotKeyExistsErr.
    func register(keyCode: UInt32 = UInt32(kVK_ANSI_J), modifiers: UInt32 = UInt32(controlKey | optionKey)) -> OSStatus {
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let cb: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            let kind = GetEventKind(event)
            DispatchQueue.main.async { kind == UInt32(kEventHotKeyPressed) ? HotKey.onPress?() : HotKey.onRelease?() }
            return noErr
        }
        let st = InstallEventHandler(GetApplicationEventTarget(), cb, 2, &types, nil, &handler)
        guard st == noErr else { return st }
        let id = EventHotKeyID(signature: OSType(0x4A525354), id: 1)   // 'JRST'
        return RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() { if let r = ref { UnregisterEventHotKey(r); ref = nil } }
}
