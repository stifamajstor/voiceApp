import SwiftUI

enum Theme {
    static let background = Color(red: 0.076, green: 0.086, blue: 0.098)
    static let surface = Color(red: 0.12, green: 0.135, blue: 0.15)
    static let surfaceHover = Color(red: 0.16, green: 0.18, blue: 0.20)
    static let stroke = Color.white.opacity(0.09)

    static let neon = Color(red: 0.42, green: 1, blue: 0.8)
    static let ice = Color(red: 0.47, green: 0.89, blue: 1)
    static let wave = LinearGradient(colors: [neon, ice], startPoint: .leading, endPoint: .trailing)

    static let textPrimary = Color(white: 0.93)
    static let textSecondary = Color(white: 0.71)
    static let warning = Color(red: 1.0, green: 0.66, blue: 0.2)
    static let danger = Color(red: 1.0, green: 0.36, blue: 0.36)
}

extension View {
    /// Rounded raised panel used to group content in the popover.
    func themeCard(padding: CGFloat = 10) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .textCase(nil)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
    }
}

/// Outlined neon button; `prominent` fills it.
struct NeonButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        NeonButtonLabel(configuration: configuration, prominent: prominent)
    }

    private struct NeonButtonLabel: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let destructive = configuration.role == .destructive
            let accent = destructive ? Theme.danger : Theme.neon
            let fillOpacity = configuration.isPressed ? 0.24 : (hovering ? 0.14 : 0.07)
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(prominent ? Theme.background : accent)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(prominent ? AnyShapeStyle(Theme.wave) : AnyShapeStyle(accent.opacity(fillOpacity)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(accent.opacity(prominent ? 0 : hovering ? 0.55 : 0.2))
                )
                .brightness(prominent && configuration.isPressed ? -0.12 : prominent && hovering ? 0.06 : 0)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}
