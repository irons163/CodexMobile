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

    var resolvedForCopy: MobileLanguage {
        guard self == .system else { return self }
        let code = Locale.autoupdatingCurrent.language.languageCode?.identifier ?? "en"
        if code == "zh" {
            return .traditionalChinese
        }
        if code == "ja" {
            return .japanese
        }
        return .english
    }
}

struct MobileCopy {
    var language: MobileLanguage

    init(rawLanguage: String) {
        language = (MobileLanguage(rawValue: rawLanguage) ?? .system).resolvedForCopy
    }

    func text(_ key: Key) -> String {
        switch language {
        case .system, .english:
            english(key)
        case .traditionalChinese:
            traditionalChinese(key)
        case .japanese:
            japanese(key)
        }
    }

    func sessions(_ count: Int) -> String {
        switch language {
        case .system, .english:
            "\(count) sessions"
        case .traditionalChinese:
            "\(count) 個 session"
        case .japanese:
            "\(count) 件のセッション"
        }
    }

    func full(_ count: Int) -> String {
        switch language {
        case .system, .english:
            "\(count) full"
        case .traditionalChinese:
            "\(count) 完整"
        case .japanese:
            "\(count) 完全"
        }
    }

    func metadata(_ count: Int) -> String {
        switch language {
        case .system, .english:
            "\(count) metadata"
        case .traditionalChinese:
            "\(count) metadata"
        case .japanese:
            "\(count) メタデータ"
        }
    }

    func items(_ count: Int) -> String {
        switch language {
        case .system, .english:
            "\(count) items"
        case .traditionalChinese:
            "\(count) 項"
        case .japanese:
            "\(count) 項目"
        }
    }

    func title(for appearance: MobileAppearance) -> String {
        switch language {
        case .system, .english:
            appearance.title
        case .traditionalChinese:
            switch appearance {
            case .system: "跟隨系統"
            case .light: "淺色"
            case .dark: "深色"
            }
        case .japanese:
            switch appearance {
            case .system: "システム"
            case .light: "ライト"
            case .dark: "ダーク"
            }
        }
    }

    func title(for density: MobileMessageDensity) -> String {
        switch language {
        case .system, .english:
            density.title
        case .traditionalChinese:
            switch density {
            case .compact: "密集"
            case .balanced: "平衡"
            case .comfortable: "寬鬆"
            }
        case .japanese:
            switch density {
            case .compact: "コンパクト"
            case .balanced: "標準"
            case .comfortable: "ゆったり"
            }
        }
    }

    func title(for fontSize: MobileTranscriptFontSize) -> String {
        switch language {
        case .system, .english:
            fontSize.title
        case .traditionalChinese:
            switch fontSize {
            case .small: "小"
            case .standard: "標準"
            case .large: "大"
            case .extraLarge: "特大"
            }
        case .japanese:
            switch fontSize {
            case .small: "小"
            case .standard: "標準"
            case .large: "大"
            case .extraLarge: "特大"
            }
        }
    }

    enum Key {
        case settings
        case done
        case interface
        case language
        case appearance
        case sessionReading
        case messageDensity
        case textSize
        case preview
        case previewBody
        case sync
        case retryCloudKit
        case newTask
        case macCodexProjects
        case tasks
        case macCompanions
        case project
        case projectCoverage
        case sessions
        case newTaskWorkspaceLabel
        case imported
        case history
        case sessionMetadata
        case workspacePath
        case sessionID
        case sourceMac
        case created
        case lastUpdated
        case synced
        case transcript
        case transcriptSynced
        case fullTranscript
        case checkingTranscript
        case retryTranscriptDownload
        case transcriptMarkedNoChunks
        case checkTranscriptAgain
        case metadataOnlySession
        case metadataOnlySessionBody
        case noTranscriptMatches
        case noTranscriptMatchesDescription
        case searchTranscript
        case privacyBoundary
        case privacyBoundaryBody
    }

    private func english(_ key: Key) -> String {
        switch key {
        case .settings: "Settings"
        case .done: "Done"
        case .interface: "Interface"
        case .language: "Language"
        case .appearance: "Appearance"
        case .sessionReading: "Session Reading"
        case .messageDensity: "Message density"
        case .textSize: "Text size"
        case .preview: "Preview"
        case .previewBody: "Role, timestamp, and message text use this density and size inside session transcripts."
        case .sync: "Sync"
        case .retryCloudKit: "Retry CloudKit"
        case .newTask: "New Task"
        case .macCodexProjects: "Mac Codex Projects"
        case .tasks: "Tasks"
        case .macCompanions: "Mac Companions"
        case .project: "Project"
        case .projectCoverage: "Project Coverage"
        case .sessions: "Sessions"
        case .newTaskWorkspaceLabel: "New task with this workspace label"
        case .imported: "Imported"
        case .history: "History"
        case .sessionMetadata: "Session Metadata"
        case .workspacePath: "Workspace path"
        case .sessionID: "Session ID"
        case .sourceMac: "Source Mac"
        case .created: "Created"
        case .lastUpdated: "Last updated"
        case .synced: "Synced"
        case .transcript: "Transcript"
        case .transcriptSynced: "Transcript synced"
        case .fullTranscript: "Full Transcript"
        case .checkingTranscript: "Checking for imported transcript..."
        case .retryTranscriptDownload: "Retry transcript download"
        case .transcriptMarkedNoChunks: "Transcript is marked as imported, but no chunks are loaded on this device yet."
        case .checkTranscriptAgain: "Check transcript again"
        case .metadataOnlySession: "Metadata-only session."
        case .metadataOnlySessionBody: "This record only contains the session title, workspace, model, and timestamps. Open the Mac companion and import this session or run a bulk transcript import to make readable user, Codex, and tool messages appear here."
        case .noTranscriptMatches: "No transcript matches"
        case .noTranscriptMatchesDescription: "Try another keyword, command, role, or tool name."
        case .searchTranscript: "Search transcript"
        case .privacyBoundary: "Privacy Boundary"
        case .privacyBoundaryBody: "By default, only metadata syncs. Full transcript text appears here only after you explicitly import selected or bulk sessions from the Mac companion, and it is stored in your private CloudKit zone."
        }
    }

    private func traditionalChinese(_ key: Key) -> String {
        switch key {
        case .settings: "設定"
        case .done: "完成"
        case .interface: "介面"
        case .language: "語言"
        case .appearance: "外觀"
        case .sessionReading: "Session 閱讀"
        case .messageDensity: "訊息密集度"
        case .textSize: "字體大小"
        case .preview: "預覽"
        case .previewBody: "Session transcript 會使用這個密集度和字體大小顯示角色、時間與訊息內容。"
        case .sync: "同步"
        case .retryCloudKit: "重試 CloudKit"
        case .newTask: "新任務"
        case .macCodexProjects: "Mac Codex 專案"
        case .tasks: "任務"
        case .macCompanions: "Mac Companion"
        case .project: "專案"
        case .projectCoverage: "專案覆蓋率"
        case .sessions: "Sessions"
        case .newTaskWorkspaceLabel: "用這個 workspace 標籤建立新任務"
        case .imported: "已匯入"
        case .history: "History"
        case .sessionMetadata: "Session metadata"
        case .workspacePath: "Workspace 路徑"
        case .sessionID: "Session ID"
        case .sourceMac: "來源 Mac"
        case .created: "建立時間"
        case .lastUpdated: "最後更新"
        case .synced: "同步時間"
        case .transcript: "Transcript"
        case .transcriptSynced: "Transcript 同步"
        case .fullTranscript: "完整 Transcript"
        case .checkingTranscript: "正在檢查已匯入的 transcript..."
        case .retryTranscriptDownload: "重試 transcript 下載"
        case .transcriptMarkedNoChunks: "這個 session 標記為已匯入 transcript，但此裝置尚未載入 chunks。"
        case .checkTranscriptAgain: "再次檢查 transcript"
        case .metadataOnlySession: "只有 metadata 的 session。"
        case .metadataOnlySessionBody: "這筆紀錄只包含 session 標題、workspace、model 和時間。請在 Mac companion 匯入此 session，或執行 bulk transcript import，讓使用者、Codex 和工具訊息顯示在這裡。"
        case .noTranscriptMatches: "沒有符合的 transcript"
        case .noTranscriptMatchesDescription: "試試其他關鍵字、command、角色或工具名稱。"
        case .searchTranscript: "搜尋 transcript"
        case .privacyBoundary: "隱私邊界"
        case .privacyBoundaryBody: "預設只同步 metadata。只有在你從 Mac companion 明確匯入選取或批次 sessions 後，完整 transcript 文字才會出現在這裡，並儲存在你的私人 CloudKit zone。"
        }
    }

    private func japanese(_ key: Key) -> String {
        switch key {
        case .settings: "設定"
        case .done: "完了"
        case .interface: "インターフェイス"
        case .language: "言語"
        case .appearance: "外観"
        case .sessionReading: "セッション表示"
        case .messageDensity: "メッセージ密度"
        case .textSize: "文字サイズ"
        case .preview: "プレビュー"
        case .previewBody: "セッション transcript の役割、時刻、本文にこの密度と文字サイズを使います。"
        case .sync: "同期"
        case .retryCloudKit: "CloudKit を再試行"
        case .newTask: "新規タスク"
        case .macCodexProjects: "Mac Codex プロジェクト"
        case .tasks: "タスク"
        case .macCompanions: "Mac Companion"
        case .project: "プロジェクト"
        case .projectCoverage: "プロジェクトのカバレッジ"
        case .sessions: "セッション"
        case .newTaskWorkspaceLabel: "この workspace ラベルで新規タスク"
        case .imported: "インポート済み"
        case .history: "履歴"
        case .sessionMetadata: "セッション metadata"
        case .workspacePath: "Workspace パス"
        case .sessionID: "Session ID"
        case .sourceMac: "元の Mac"
        case .created: "作成日時"
        case .lastUpdated: "最終更新"
        case .synced: "同期日時"
        case .transcript: "Transcript"
        case .transcriptSynced: "Transcript 同期"
        case .fullTranscript: "完全な Transcript"
        case .checkingTranscript: "インポート済み transcript を確認中..."
        case .retryTranscriptDownload: "Transcript ダウンロードを再試行"
        case .transcriptMarkedNoChunks: "Transcript はインポート済みですが、この端末には chunks がまだありません。"
        case .checkTranscriptAgain: "Transcript を再確認"
        case .metadataOnlySession: "Metadata のみのセッションです。"
        case .metadataOnlySessionBody: "この記録には session タイトル、workspace、model、時刻のみが含まれます。Mac companion でこの session をインポートするか、bulk transcript import を実行すると、ユーザー、Codex、ツールのメッセージがここに表示されます。"
        case .noTranscriptMatches: "一致する transcript はありません"
        case .noTranscriptMatchesDescription: "別のキーワード、command、役割、ツール名を試してください。"
        case .searchTranscript: "Transcript を検索"
        case .privacyBoundary: "プライバシー境界"
        case .privacyBoundaryBody: "既定では metadata のみ同期します。Mac companion から選択または一括インポートした場合だけ完全な transcript テキストが表示され、プライベート CloudKit zone に保存されます。"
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
