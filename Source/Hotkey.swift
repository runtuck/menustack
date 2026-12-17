// A global keyboard shortcut through Carbon's RegisterEventHotKey (needs no permission).

import Carbon.HIToolbox
import Foundation

@MainActor
final class Hotkey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    nonisolated(unsafe) private static var current: Hotkey?

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
        Hotkey.current = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkey.current?.action() } }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// Registers the preset, or nothing for nil. Returns false if another app already owns the combination.
    @discardableResult
    func set(_ preset: ShortcutPreset?) -> Bool {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        guard let preset else { return true }
        let id = EventHotKeyID(signature: OSType(0x4D53_544B), id: 1) // 'MSTK'
        let status = RegisterEventHotKey(preset.keyCode, preset.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }
}
