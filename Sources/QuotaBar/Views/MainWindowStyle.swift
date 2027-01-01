import QuotaBarCore
import SwiftUI

/// Text sizes of the main window, which is read at arm's length: nothing smaller than 13 pt.
/// The menu bar panel and the floating ball are more compact and keep their own sizes.
/// No weight above semibold: heavier ones fill in the strokes of Chinese characters.
extension Font {
    static let pageTitle = Font.system(size: 24, weight: .semibold, design: .rounded)
    static let sectionTitle = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let rowTitle = Font.system(size: 14, weight: .medium)
    /// Names and amounts inside lists and tables.
    static let figure = Font.system(size: 14, weight: .semibold, design: .rounded)
    /// Buttons, chips, badges and column titles.
    static let control = Font.system(size: 13, weight: .semibold, design: .rounded)
    static let note = Font.system(size: 13)
}

struct AppIconImage: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .antialiased(true)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.rowTitle)
                    .foregroundStyle(Theme.ink.opacity(0.75))
                Text(title)
                    .font(.sectionTitle)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.vertical, 14)
            content
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
    }
}

extension View {
    /// Spacing of every settings row, with a line that separates it from whatever is above.
    func settingsRow() -> some View {
        padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Divider().overlay(Theme.ink.opacity(0.08)) }
    }
}

/// Title, an optional note under it, and the control at the trailing edge.
struct SettingsRow<Control: View>: View {
    let title: String
    var note = ""
    var noteColor = Theme.ink.opacity(0.7)
    var problem: String?
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.rowTitle)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                if !note.isEmpty {
                    Text(note).foregroundStyle(noteColor)
                }
                if let problem {
                    Text(problem).foregroundStyle(Theme.alert)
                }
            }
            .font(.note)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 460, alignment: .leading)
            Spacer(minLength: 0)
            control
        }
        .settingsRow()
    }
}

struct SettingsToggleRow: View {
    let title: String
    var note = ""
    var problem: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, note: note, problem: problem) {
            Button {
                withAnimation(Motion.quick) {
                    isOn.toggle()
                }
            } label: {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Theme.positiveFill : Theme.toggleOff)
                        .frame(width: 32, height: 18)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 14, height: 14)
                        .padding(.horizontal, 2)
                }
            }
            .buttonStyle(PressableButtonStyle())
        }
        .accessibilityRepresentation {
            Toggle(isOn: $isOn) {
                Text(title)
                if !note.isEmpty { Text(note) }
                if let problem { Text(problem) }
            }
        }
    }
}

/// One choice out of a few, side by side in a capsule.
struct OptionPicker<Value: Hashable, Label: View>: View {
    let options: [Value]
    @Binding var selection: Value
    @ViewBuilder let label: (Value) -> Label

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button {
                    selection = option
                } label: {
                    HStack(spacing: 4) { label(option) }
                        .font(.control)
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(selected ? Theme.ink.opacity(0.18) : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.ink.opacity(0.06), in: Capsule())
        .fixedSize()
    }
}

extension View {
    /// Redraws everything when the language changes, and writes dates and chart axes in that language.
    func interfaceLanguage(_ language: AppLanguage) -> some View {
        id(language).environment(\.locale, AppLanguage.locale)
    }
}
