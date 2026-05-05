import SwiftUI

enum MobileAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum MobileLanguage: String, CaseIterable, Identifiable {
    case system
    case english
    case traditionalChinese
    case japanese

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .english: "English"
        case .traditionalChinese: "繁體中文"
        case .japanese: "日本語"
        }
    }

    var locale: Locale {
        switch self {
        case .system:
            .autoupdatingCurrent
        case .english:
            Locale(identifier: "en")
        case .traditionalChinese:
            Locale(identifier: "zh-Hant")
        case .japanese:
            Locale(identifier: "ja")
        }
    }
}

enum MobileMessageDensity: String, CaseIterable, Identifiable {
    case compact
    case balanced
    case comfortable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .balanced: "Balanced"
        case .comfortable: "Comfortable"
        }
    }

    var pageHorizontalPadding: CGFloat {
        switch self {
        case .compact: 12
        case .balanced: 16
        case .comfortable: 18
        }
    }

    var pageVerticalPadding: CGFloat {
        switch self {
        case .compact: 10
        case .balanced: 14
        case .comfortable: 16
        }
    }

    var sectionSpacing: CGFloat {
        switch self {
        case .compact: 10
        case .balanced: 14
        case .comfortable: 18
        }
    }

    var transcriptSpacing: CGFloat {
        switch self {
        case .compact: 6
        case .balanced: 8
        case .comfortable: 10
        }
    }

    var bubbleHorizontalPadding: CGFloat {
        switch self {
        case .compact: 8
        case .balanced: 10
        case .comfortable: 12
        }
    }

    var bubbleVerticalPadding: CGFloat {
        switch self {
        case .compact: 6
        case .balanced: 9
        case .comfortable: 12
        }
    }

    var bubbleCornerRadius: CGFloat {
        switch self {
        case .compact: 10
        case .balanced: 13
        case .comfortable: 16
        }
    }

    var lineSpacing: CGFloat {
        switch self {
        case .compact: 0
        case .balanced: 1.5
        case .comfortable: 3
        }
    }
}

enum MobileTranscriptFontSize: String, CaseIterable, Identifiable {
    case small
    case standard
    case large
    case extraLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Small"
        case .standard: "Standard"
        case .large: "Large"
        case .extraLarge: "XL"
        }
    }

    var pointSize: CGFloat {
        switch self {
        case .small: 11.5
        case .standard: 12.5
        case .large: 14
        case .extraLarge: 16
        }
    }
}

@main
struct CodexMobileApp: App {
    @State private var store = CodexCloudStore(role: .controller)
    @AppStorage("Mobile.appearance") private var appearanceRaw = MobileAppearance.system.rawValue
    @AppStorage("Mobile.language") private var languageRaw = MobileLanguage.system.rawValue

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CodexMobileSampleTask") {
                TaskDetailView.sampleHarness
            } else {
                mobileRoot
            }
            #else
            mobileRoot
            #endif
        }
    }

    private var mobileRoot: some View {
        MobileRootView(store: store)
            .environment(\.locale, selectedLanguage.locale)
            .preferredColorScheme(selectedAppearance.colorScheme)
    }

    private var selectedAppearance: MobileAppearance {
        MobileAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var selectedLanguage: MobileLanguage {
        MobileLanguage(rawValue: languageRaw) ?? .system
    }
}
