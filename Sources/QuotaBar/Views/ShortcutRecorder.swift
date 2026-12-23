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
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("開關面板的快捷鍵")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.92))
                Text(hint)
                    .font(.system(size: 9.5))
                    .foregroundStyle(hotKey.isRejected || needsModifier ? Theme.warning : Theme.ink.opacity(0.6))
            }
            Spacer()
            Button { monitor == nil ? start() : stop() } label: {
                Text(monitor != nil ? "請按下按鍵…" : shortcut?.displayText ?? "設定")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.ink.opacity(monitor != nil ? 0.24 : 0.12)))
            }
            .buttonStyle(PressableButtonStyle())
            if shortcut != nil, monitor == nil {
                Button { shortcut = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink.opacity(0.6))
                }
                .buttonStyle(PressableButtonStyle())
                .help("移除快捷鍵")
                .accessibilityLabel("移除快捷鍵")
            }
        }
        .onDisappear(perform: stop)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private var hint: String {
        if needsModifier { return "要包含 ⌘、⌥ 或 ⌃，才不會影響一般打字" }
        if hotKey.isRejected { return "這組按鍵已被其他程式使用，請換一組" }
        return "在任何程式中按下即可開啟或關閉；不需要額外權限"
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
