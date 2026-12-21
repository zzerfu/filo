import Carbon
import FiloCore
import Foundation

@MainActor
final class GlobalHotKeyManager {
    static let shared = GlobalHotKeyManager()

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    func register(shortcut: GlobalSearchShortcut, onTrigger: @escaping () -> Void) {
        unregister()
        self.onTrigger = onTrigger
        guard shortcut != .disabled else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let handler: EventHandlerUPP = { _, _, _ -> OSStatus in
            DispatchQueue.main.async {
                GlobalHotKeyManager.shared.onTrigger?()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )

        let modifiers: UInt32
        switch shortcut {
        case .optionSpace:
            modifiers = UInt32(optionKey)
        case .commandShiftSpace:
            modifiers = UInt32(cmdKey | shiftKey)
        case .controlSpace:
            modifiers = UInt32(controlKey)
        case .disabled:
            return
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x46494C4F), id: 1) // 'FILO'
        RegisterEventHotKey(
            UInt32(kVK_Space),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
