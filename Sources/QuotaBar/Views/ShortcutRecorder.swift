import AppKit
import QuotaBarCore
import SwiftUI

/// Shows the global shortcut; click it, then press the new keys. Esc cancels.
struct ShortcutRecorder: View {
    @Binding var shortcut: GlobalShortcut?
    @ObservedObject private var hotKey = GlobalHotKey.shared
    @State private var monitor: Any?
    @State private var needsModifier = false

    var body: some View {
        SettingsRow(title: L("開關面板的快捷鍵", "Shortcut to open or close the panel"), note: hint,
                    noteColor: hotKey.isRejected || needsModifier ? Theme.alert : Theme.ink.opacity(0.7)) {
            Button { monitor == nil ? start() : stop() } label: {
                Text(monitor != nil ? L("請按下按鍵…", "Press keys…") : shortcut?.displayText ?? L("設定", "Set"))
                    .font(.control)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink.opacity(monitor != nil ? 0.24 : 0.12)))
            }
            .buttonStyle(PressableButtonStyle())
            if shortcut != nil, monitor == nil {
                Button { shortcut = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.rowTitle).foregroundStyle(Theme.ink.opacity(0.6))
                }
                .buttonStyle(PressableButtonStyle())
                .help(L("移除快捷鍵", "Remove the shortcut"))
                .accessibilityLabel(L("移除快捷鍵", "Remove the shortcut"))
            }
        }
        .onDisappear(perform: stop)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private var hint: String {
        if needsModifier { return L("要包含 ⌘、⌥ 或 ⌃，才不會影響一般打字", "Include ⌘, ⌥ or ⌃ so normal typing still works") }
        if hotKey.isRejected { return L("這組按鍵已被其他程式使用，請換一組", "Another app already uses these keys. Try different ones") }
        return L("在任何程式中按下即可開啟或關閉", "Works in any app")
    }

    private func start() {
        needsModifier = false
        GlobalHotKey.shared.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.keyCode == 53, flags.isEmpty {
                stop()
            } else if let new = GlobalShortcut(keyCode: UInt32(event.keyCode), modifiers: Self.mask(flags),
                                               key: event.charactersIgnoringModifiers ?? "") {
                shortcut = new
                stop()
            } else {
                needsModifier = true
            }
            return nil // never let the keys being recorded act on the window
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        needsModifier = false
        GlobalHotKey.shared.isPaused = false
    }

    private static func mask(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= GlobalShortcut.command }
        if flags.contains(.shift) { mask |= GlobalShortcut.shift }
        if flags.contains(.option) { mask |= GlobalShortcut.option }
        if flags.contains(.control) { mask |= GlobalShortcut.control }
        return mask
    }
}
