import AppKit
import Carbon.HIToolbox
import QuotaBarCore

/// Registers one system-wide hot key. macOS reports only this combination, so no Accessibility permission is needed
/// and no other typing is seen.
@MainActor
final class GlobalHotKey: ObservableObject {
    static let shared = GlobalHotKey()

    /// Another app holds the combination exclusively, so pressing it would never reach this one.
    @Published private(set) var isRejected = false
    var onPress: (() -> Void)?
    /// While a new shortcut is being recorded: a registered one would be swallowed before the recorder sees it.
    var isPaused = false { didSet { register() } }
    var shortcut: GlobalShortcut? { didSet { register() } }

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private func register() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        guard !isPaused, let shortcut else {
            isRejected = false
            return
        }
        installHandler()
        // Only an exclusive request reports such a conflict, but keeping it would silently take the keys from apps
        // that share them. So ask exclusively first, then register shared.
        var probe: EventHotKeyRef?
        var status = Self.request(shortcut, options: OptionBits(kEventHotKeyExclusive), &probe)
        if let probe { UnregisterEventHotKey(probe) }
        if status == noErr { status = Self.request(shortcut, options: 0, &hotKey) }
        isRejected = status != noErr
    }

    private static func request(_ shortcut: GlobalShortcut, options: OptionBits, _ ref: inout EventHotKeyRef?) -> OSStatus {
        RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: 0x5556_4B59, id: 1),
                            GetApplicationEventTarget(), options, &ref)
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { GlobalHotKey.shared.onPress?() }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}
