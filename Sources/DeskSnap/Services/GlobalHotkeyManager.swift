import Carbon.HIToolbox
import DeskSnapCore
import Foundation

/// Registers a customizable kernel-delivered system global hotkey with zero idle CPU usage
/// and no Accessibility permission required.
@MainActor
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?
    private var currentShortcut: GlobalHotkeyShortcut?
    private var isPaused = false

    private let hotKeyID = EventHotKeyID(signature: 0x44534E50, id: 1) // 'DSNP'

    private init() {}

    /// Applies enabled state + custom shortcut. Returns true if registered (or cleanly disabled).
    @discardableResult
    func configure(
        enabled: Bool,
        shortcut: GlobalHotkeyShortcut,
        onTrigger: @escaping () -> Void
    ) -> Bool {
        self.onTrigger = onTrigger
        self.currentShortcut = shortcut

        guard enabled, !isPaused else {
            unregister()
            return true
        }
        return register(shortcut: shortcut)
    }

    /// Temporarily unregisters while the user is recording a new shortcut so pressing the old one won't trigger.
    func setPausedForRecording(_ paused: Bool, enabled: Bool, shortcut: GlobalHotkeyShortcut) {
        self.isPaused = paused
        if paused {
            unregister()
        } else if enabled {
            _ = register(shortcut: shortcut)
        }
    }

    private func register(shortcut: GlobalHotkeyShortcut) -> Bool {
        unregister()
        guard shortcut.isValid else { return false }

        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, eventRef, _ -> OSStatus in
                    guard let eventRef else { return OSStatus(eventNotHandledErr) }
                    var hkID = EventHotKeyID()
                    let err = GetEventParameter(
                        eventRef,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hkID
                    )
                    if err == noErr && hkID.signature == 0x44534E50 && hkID.id == 1 {
                        Task { @MainActor in
                            GlobalHotkeyManager.shared.onTrigger?()
                        }
                        return noErr
                    }
                    return OSStatus(eventNotHandledErr)
                },
                1,
                &eventType,
                nil,
                &eventHandlerRef
            )
            guard status == noErr else { return false }
        }

        var ref: EventHotKeyRef?
        let regStatus = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if regStatus == noErr {
            hotKeyRef = ref
            return true
        }
        return false
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }
}
