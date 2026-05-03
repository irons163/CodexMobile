import SwiftUI

enum MobileTheme {
    static func screenBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.055, green: 0.058, blue: 0.075)
            : Color(red: 0.949, green: 0.949, blue: 0.969)
    }

    static func cardBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.100, green: 0.110, blue: 0.140)
            : .white
    }

    static func elevatedBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.125, green: 0.140, blue: 0.175)
            : Color(red: 0.965, green: 0.965, blue: 0.980)
    }

    static func insetBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.065)
            : Color(red: 0.950, green: 0.950, blue: 0.965)
    }

    static func pillBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.105)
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

    static func heroGradient(
        _ colorScheme: ColorScheme,
        first: Color = .blue,
        second: Color = .green
    ) -> LinearGradient {
        LinearGradient(
            colors: [
                first.opacity(colorScheme == .dark ? 0.30 : 0.14),
                second.opacity(colorScheme == .dark ? 0.20 : 0.10),
                elevatedBackground(colorScheme)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func cardShadow(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.black.opacity(0.28)
            : Color.black.opacity(0.025)
    }
}

private struct MobileCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(MobileTheme.hairline(colorScheme))
            }
            .shadow(color: MobileTheme.cardShadow(colorScheme), radius: 14, y: 6)
    }
}

extension View {
    func mobileCard() -> some View {
        modifier(MobileCardModifier())
    }
}
