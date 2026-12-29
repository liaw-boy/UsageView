import AppKit
import SwiftUI

/// Every animation in the app goes through here, so the system's "Reduce motion" setting turns all of them off.
@MainActor
enum Motion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// nil (jump straight to the end state) when the user asked for less motion.
    static func allow(_ animation: Animation) -> Animation? { isReduced ? nil : animation }
    static func duration(_ seconds: TimeInterval) -> TimeInterval { isReduced ? 0 : seconds }

    /// `quick` answers a click or hover; `value` moves rings, bars and digits slowly enough to be seen.
    static var quick: Animation? { allow(.easeInOut(duration: 0.16)) }
    static var value: Animation? { allow(.spring(response: 0.55, dampingFraction: 0.82)) }
    /// Rings filling as a dashboard opens: longer, because the popover is still fading in when it starts.
    static var reveal: Animation? { allow(.spring(response: 0.7, dampingFraction: 0.85)) }
}

/// How much of every ring and bar is drawn, 0...1. The default is full so that images rendered off screen
/// (menu bar, share cards) are never caught mid-animation; only an opening dashboard plays it from 0.
private struct GaugeRevealKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    var gaugeReveal: Double {
        get { self[GaugeRevealKey.self] }
        set { self[GaugeRevealKey.self] = newValue }
    }
}

extension View {
    /// Digits roll to the new number.
    func rolling(_ value: Double) -> some View {
        contentTransition(.numericText(value: value)).animation(Motion.value, value: value)
    }
}

/// Plain look that gives way slightly while pressed.
struct PressableButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.isReduced ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.75 : isEnabled ? 1 : 0.5)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}
