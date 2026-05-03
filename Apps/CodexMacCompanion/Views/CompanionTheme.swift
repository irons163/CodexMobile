import SwiftUI

enum CompanionTheme {
    static func screenBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.055, green: 0.060, blue: 0.072)
            : Color(red: 0.945, green: 0.948, blue: 0.958)
    }

    static func sidebarBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.070, green: 0.076, blue: 0.092)
            : Color(red: 0.965, green: 0.968, blue: 0.976)
    }

    static func panelBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.105, green: 0.116, blue: 0.142)
            : .white
    }

    static func insetBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.060)
            : Color.black.opacity(0.035)
    }

    static func pillBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.095)
            : Color.white.opacity(0.72)
    }

    static func hairline(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.085)
            : Color.black.opacity(0.055)
    }

    static func tintFill(_ tint: Color, _ colorScheme: ColorScheme) -> Color {
        tint.opacity(colorScheme == .dark ? 0.22 : 0.12)
    }

    static func heroGradient(_ colorScheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: [
                Color.blue.opacity(colorScheme == .dark ? 0.28 : 0.13),
                Color.teal.opacity(colorScheme == .dark ? 0.18 : 0.09),
                panelBackground(colorScheme)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func panelShadow(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.black.opacity(0.30)
            : Color.black.opacity(0.035)
    }
}

private struct CompanionPanelModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(18)
            .background(CompanionTheme.panelBackground(colorScheme), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(CompanionTheme.hairline(colorScheme))
            }
            .shadow(color: CompanionTheme.panelShadow(colorScheme), radius: 16, y: 8)
    }
}

extension View {
    func companionPanel(cornerRadius: CGFloat = 18) -> some View {
        modifier(CompanionPanelModifier(cornerRadius: cornerRadius))
    }
}
