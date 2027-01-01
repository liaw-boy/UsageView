import QuotaBarCore
import SwiftUI

/// Short feedback at the bottom of a page. With `undo` it stays longer and offers a way back.
struct Toast {
    let id = UUID()
    let text: String
    var undo: (() -> Void)?
}

extension View {
    /// Pass `undoShortcut: false` while a text field has the focus, so ⌘Z keeps undoing typing.
    func toast(_ item: Binding<Toast?>, undoShortcut: Bool = true) -> some View {
        overlay(alignment: .bottom) { ToastHost(item: item, undoShortcut: undoShortcut) }
    }
}

private struct ToastHost: View {
    @Binding var item: Toast?
    let undoShortcut: Bool

    var body: some View {
        ZStack {
            if let toast = item {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.positive)
                        .accessibilityHidden(true)
                    Text(toast.text)
                        .foregroundStyle(Theme.ink)
                    if let undo = toast.undo {
                        Button(L("復原", "Undo")) {
                            guard item?.id == toast.id else { return } // a toast that is fading out still takes clicks
                            item = nil
                            undo()
                        }
                        .buttonStyle(PressableButtonStyle())
                        .foregroundStyle(Theme.info)
                        .help(undoShortcut ? L("放回原處（⌘Z）", "Put back (⌘Z)") : L("放回原處", "Put back"))
                        .keyboardShortcut(undoShortcut ? KeyboardShortcut("z") : nil)
                    }
                }
                .font(.control)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Theme.cardBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardHoverBorder, lineWidth: 1))
                .padding(.bottom, 16)
                .id(toast.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.quick, value: item?.id)
        // Restarted by a newer toast, so an old timer never cuts it short.
        .task(id: item?.id) {
            guard let toast = item else { return }
            AccessibilityNotification.Announcement(toast.text).post()
            try? await Task.sleep(for: .seconds(toast.undo == nil ? 2.5 : 8))
            if !Task.isCancelled { item = nil }
        }
    }
}
