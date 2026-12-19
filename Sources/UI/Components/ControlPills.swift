import SwiftUI

/// Compact pill-styled switch with single-line label lock and smooth hover/state transitions.
struct SwitchPill: View {
    enum Size {
        case regular
        case compact

        var fontSize: CGFloat {
            switch self {
            case .regular: return 13.5
            case .compact: return 12
            }
        }

        var controlSize: ControlSize {
            switch self {
            case .regular: return .regular
            case .compact: return .mini
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .regular: return 11
            case .compact: return 8
            }
        }

        var spacing: CGFloat {
            switch self {
            case .regular: return 8
            case .compact: return 5
            }
        }

        var cornerRadius: CGFloat {
            switch self {
            case .regular: return 8
            case .compact: return 5
            }
        }
    }

    let title: String
    let isOn: Binding<Bool>
    let isActive: Bool
    var size: Size = .regular
    var disabled: Bool = false

    @State private var isHovered: Bool = false

    var body: some View {
        HStack(spacing: size.spacing) {
            Text(title)
                .font(.system(size: size.fontSize, weight: .medium))
                .foregroundColor(isActive ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(size.controlSize)
                .disabled(disabled)
        }
        .padding(.horizontal, size.horizontalPadding)
        .padding(.vertical, size == .regular ? 0 : 3)
        .frame(height: size == .regular ? 32 : nil)
        .background(
            Color(nsColor: .controlBackgroundColor)
                .opacity(isHovered && !disabled ? 0.98 : 0.75)
        )
        .overlay(
            RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                .stroke(
                    Color(nsColor: .separatorColor)
                        .opacity(isHovered && !disabled ? 0.65 : 0.4),
                    lineWidth: 1
                )
        )
        .cornerRadius(size.cornerRadius)
        .fixedSize(horizontal: true, vertical: false)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .animation(.easeInOut(duration: 0.16), value: isActive)
        .onHover { isHovered = $0 }
    }
}

/// Native-feeling macOS pill button style with subtle hover lift and tactile press feedback.
struct PillActionButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var isEnabled: Bool = true
    var height: CGFloat = 32
    var cornerRadius: CGFloat = 8

    @State private var isHovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(borderColor(isPressed: configuration.isPressed), lineWidth: 1)
            )
            .cornerRadius(cornerRadius)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1.0)
            .opacity(isEnabled ? 1.0 : 0.45)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .animation(.easeInOut(duration: 0.16), value: isActive)
            .onHover { isHovered = $0 }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isActive && isEnabled {
            return Color.accentColor.opacity(isPressed ? 0.18 : (isHovered ? 0.14 : 0.10))
        }
        return Color(nsColor: .controlBackgroundColor).opacity(isPressed ? 0.55 : (isHovered && isEnabled ? 0.98 : 0.75))
    }

    private func borderColor(isPressed: Bool) -> Color {
        if isActive && isEnabled {
            return Color.accentColor.opacity(isPressed ? 0.55 : (isHovered ? 0.48 : 0.35))
        }
        return Color(nsColor: .separatorColor).opacity(isHovered && isEnabled ? 0.65 : 0.4)
    }
}

/// Reusable tinted capsule/tag badge used for status indicators and log categories.
struct BadgeChip: View {
    let text: String
    let tint: Color
    var fontWeight: Font.Weight = .medium
    var horizontalPadding: CGFloat = 6
    var cornerRadius: CGFloat = 5

    var body: some View {
        Text(text)
            .font(.caption2.weight(fontWeight))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 2)
            .background(tint.opacity(0.13))
            .foregroundColor(tint)
            .cornerRadius(cornerRadius)
    }
}
