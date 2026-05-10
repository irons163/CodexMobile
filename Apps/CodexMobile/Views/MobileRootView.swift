import SwiftUI

struct MobileRootView: View {
    var store: CodexCloudStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedSidebarItem: SidebarItem?
    @State private var isShowingComposer = false
    @State private var isShowingSettings = false
    @State private var isCheckingMacCompanions = false
    @State private var composerWorkspaceAlias = "default"
    @State private var composerPrompt = ""
    @State private var localHistoryPairingCode = ""
    @State private var isLocalHistorySyncing = false
    @State private var localBrowser = CodexLocalCompanionBrowser()
    @AppStorage("Mobile.historyListFilter") private var historyListFilterRaw = HistoryListFilter.all.rawValue
    @AppStorage("Mobile.language") private var languageRaw = MobileLanguage.system.rawValue

    private var macCompanions: [CodexDevice] {
        var devicesByID = Dictionary(
            uniqueKeysWithValues: store.devices
                .filter { $0.role == .macCompanion }
                .map { ($0.id, $0) }
        )

        for localCompanion in localBrowser.companions {
            if var existingDevice = devicesByID[localCompanion.id] {
                existingDevice.lastSeenAt = max(existingDevice.lastSeenAt, localCompanion.discoveredAt)
                existingDevice.capabilities = Array(Set(existingDevice.capabilities + localCompanion.device.capabilities)).sorted()
                devicesByID[localCompanion.id] = existingDevice
            } else {
                devicesByID[localCompanion.id] = localCompanion.device
            }
        }

        return devicesByID.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    private var copy: MobileCopy {
        MobileCopy(rawLanguage: languageRaw)
    }

    private var historyListFilter: HistoryListFilter {
        HistoryListFilter(rawValue: historyListFilterRaw) ?? .all
    }

    private var filteredHistorySessions: [CodexHistorySession] {
        historyListFilter.filter(store.historySessions)
    }

    private var historyProjects: [CodexHistoryProject] {
        CodexHistoryProject.group(filteredHistorySessions)
    }

    private var fullTranscriptHistoryCount: Int {
        store.historySessions.filter(\.hasImportedFullTranscript).count
    }

    private var metadataOnlyHistoryCount: Int {
        max(0, store.historySessions.count - fullTranscriptHistoryCount)
    }

    private var importedTranscriptItemCount: Int {
        store.historySessions.reduce(0) { $0 + $1.fullTranscriptItemCount }
    }

    private var importedTranscriptChunkCount: Int {
        store.historySessions.reduce(0) { $0 + $1.fullTranscriptChunkCount }
    }

    private var latestHistorySyncDate: Date? {
        store.historySessions.map(\.syncedAt).max()
    }

    private var latestFullTranscriptSyncDate: Date? {
        store.historySessions.compactMap(\.fullTranscriptSyncedAt).max()
    }

    private var localHistoryCompanion: CodexLocalCompanion? {
        localBrowser.companions.first(where: \.supportsHistorySync)
    }

    private var isLocalHistoryPairingRequired: Bool {
        guard let localHistoryCompanion else { return false }
        return !CodexLocalPairingStore.isTrustedKeyRegistered(for: localHistoryCompanion.id)
    }

    private var normalizedLocalHistoryPairingCode: String {
        CodexLocalNetwork.normalizedPairingCode(localHistoryPairingCode)
    }

    private var isHistoryPlaceholderLoading: Bool {
        store.isHistorySyncing
            || isLocalHistorySyncing
            || (store.backendMode == .cloudKit && store.historySessions.isEmpty && store.lastSyncReport == nil)
    }

    private var shouldShowDefaultDetailSelection: Bool {
        horizontalSizeClass == .regular
    }

    private var selectedTask: CodexTask? {
        if case .task(let id) = selectedSidebarItem {
            return store.tasks.first { $0.id == id }
        }

        if selectedSidebarItem == nil, shouldShowDefaultDetailSelection {
            return store.tasks.first
        }

        return nil
    }

    private var selectedHistorySession: CodexHistorySession? {
        if case .history(let id) = selectedSidebarItem {
            return store.historySessions.first { $0.id == id }
        }

        if selectedSidebarItem == nil, shouldShowDefaultDetailSelection, store.tasks.isEmpty {
            return filteredHistorySessions.first
        }

        return nil
    }

    private var selectedHistoryProject: CodexHistoryProject? {
        guard case .historyProject(let id) = selectedSidebarItem else {
            return nil
        }
        return historyProjects.first { $0.id == id }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailPane
        }
        .sheet(isPresented: $isShowingComposer) {
            TaskComposerView(
                store: store,
                localCompanions: localBrowser.companions,
                initialWorkspaceAlias: composerWorkspaceAlias,
                initialPrompt: composerPrompt
            )
            .presentationDetents([.large])
        }
        .sheet(isPresented: $isShowingSettings) {
            MobileSettingsView()
        }
        .task {
            localBrowser.start()
            await runRefreshLoop()
        }
        .onChange(of: localBrowser.companions) { _, companions in
            store.applyLocalNetworkCompanions(companions)
            Task { await syncLocalHistoryIfPossible() }
        }
        .onChange(of: localHistoryPairingCode) { _, newValue in
            let normalized = CodexLocalNetwork.normalizedPairingCode(newValue)
            if normalized != newValue {
                localHistoryPairingCode = normalized
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task {
                await store.syncNow(includeHistory: false)
                await syncLocalHistoryIfPossible()
            }
        }
        .onChange(of: historyListFilterRaw) { _, _ in
            switch selectedSidebarItem {
            case .history(let id) where !filteredHistorySessions.contains(where: { $0.id == id }):
                selectedSidebarItem = nil
            case .historyProject(let id) where !historyProjects.contains(where: { $0.id == id }):
                selectedSidebarItem = nil
            default:
                break
            }
        }
        .overlay(alignment: .bottom) {
            if let message = store.lastErrorMessage {
                ErrorToast(message: message)
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selectedSidebarItem) {
            Section {
                DashboardHeroCard(
                    taskCount: store.tasks.count,
                    historyCount: store.historySessions.count,
                    fullTranscriptCount: fullTranscriptHistoryCount,
                    macCount: macCompanions.count,
                    backendMode: store.backendMode,
                    isSyncing: store.isSyncing
                )
                .listCardRow()
            }

            Section {
                CloudSyncDiagnosticsCard(
                    report: store.lastSyncReport,
                    statusMessage: store.statusMessage,
                    errorMessage: store.lastErrorMessage,
                    isSyncing: store.isSyncing
                ) {
                    Task {
                        if store.backendMode == .simulatorDemo {
                            await store.retryCloudKit()
                        } else {
                            await store.syncNow(includeHistory: true)
                        }
                    }
                }
                .listCardRow()
            }

            Section {
                LocalRelayStatusCard(
                    companions: localBrowser.companions,
                    isBrowsing: localBrowser.isBrowsing,
                    statusMessage: localBrowser.statusMessage
                )
                .listCardRow()
            }

            if !store.historySessions.isEmpty {
                Section {
                    HistoryImportStatusCard(
                        totalCount: store.historySessions.count,
                        fullCount: fullTranscriptHistoryCount,
                        metadataOnlyCount: metadataOnlyHistoryCount,
                        importedItemCount: importedTranscriptItemCount,
                        importedChunkCount: importedTranscriptChunkCount,
                        latestMetadataSync: latestHistorySyncDate,
                        latestTranscriptSync: latestFullTranscriptSyncDate
                    )
                    .listCardRow()
                }
            }

            if store.backendMode == .simulatorDemo, let message = store.statusMessage {
                Section {
                    ModeNoticeCard(message: message) {
                        Task { await store.retryCloudKit() }
                    }
                    .listCardRow()
                }
            }

            Section {
                if store.historySessions.isEmpty {
                    EmptyHistoryCard(
                        isLoading: isHistoryPlaceholderLoading,
                        localCompanionName: localHistoryCompanion?.name,
                        requiresLocalPairing: isLocalHistoryPairingRequired,
                        localPairingCode: $localHistoryPairingCode,
                        isLocalHistorySyncing: isLocalHistorySyncing
                    ) {
                        Task { await store.syncNow(includeHistory: true) }
                    } syncLocalHistory: {
                        syncLocalHistoryFromDashboard()
                    }
                        .listCardRow()
                } else {
                    HistoryFilterControl(
                        selection: $historyListFilterRaw,
                        totalCount: store.historySessions.count,
                        fullCount: fullTranscriptHistoryCount,
                        metadataOnlyCount: metadataOnlyHistoryCount
                    )
                    .listCardRow()

                    if historyProjects.isEmpty {
                        EmptyFilteredHistoryCard(filter: historyListFilter) {
                            historyListFilterRaw = HistoryListFilter.all.rawValue
                        }
                            .listCardRow()
                    } else {
                        ForEach(historyProjects) { project in
                            HistoryProjectRow(project: project)
                                .tag(SidebarItem.historyProject(project.id))
                                .listCardRow()
                        }
                    }
                }
            } header: {
                SectionHeader(title: copy.text(.macCodexProjects), count: historyProjects.count)
            }

            Section {
                if store.tasks.isEmpty {
                    EmptyTasksCard {
                        showComposer()
                    }
                    .listCardRow()
                } else {
                    ForEach(store.tasks) { task in
                        TaskRow(task: task, latestEvent: store.events(for: task.id).last)
                            .tag(SidebarItem.task(task.id))
                            .listCardRow()
                    }
                }
            } header: {
                SectionHeader(title: copy.text(.tasks), count: store.tasks.count)
            }

            Section {
                if macCompanions.isEmpty {
                    EmptyMacCompanionCard(isSyncing: isCheckingMacCompanions) {
                        checkMacCompanions()
                    }
                    .listCardRow()
                } else {
                    ForEach(macCompanions) { device in
                        DeviceRow(device: device)
                            .listCardRow()
                    }
                }
            } header: {
                SectionHeader(title: copy.text(.macCompanions), count: macCompanions.count)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(MobileTheme.screenBackground(colorScheme))
        .navigationTitle("Codex Mobile")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Task {
                        if store.backendMode == .simulatorDemo {
                            await store.retryCloudKit()
                        } else {
                            await store.syncNow(includeHistory: true)
                        }
                    }
                } label: {
                    Label(store.backendMode == .simulatorDemo ? copy.text(.retryCloudKit) : copy.text(.sync), systemImage: "arrow.clockwise")
                }
                .disabled(store.isSyncing)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    showComposer()
                } label: {
                    Label(copy.text(.newTask), systemImage: "plus")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingSettings = true
                } label: {
                    Label(copy.text(.settings), systemImage: "gearshape")
                }
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let selectedHistorySession {
            HistorySessionDetailView(
                session: selectedHistorySession,
                store: store,
                localCompanions: localBrowser.companions
            ) { session in
                showComposer(workspaceAlias: session.workspaceDisplayName)
            }
        } else if let selectedHistoryProject {
            HistoryProjectDetailView(
                project: selectedHistoryProject,
                tasks: tasks(for: selectedHistoryProject),
                latestEvent: { task in store.events(for: task.id).last }
            ) { session in
                selectedSidebarItem = .history(session.id)
            } selectTask: { task in
                selectedSidebarItem = .task(task.id)
            } newTask: { project in
                showComposer(workspaceAlias: project.displayName)
            }
        } else if let selectedTask {
            TaskDetailView(
                task: selectedTask,
                events: store.events(for: selectedTask.id),
                approval: store.approval(for: selectedTask.id),
                isSyncing: store.isSyncing,
                syncStatusMessage: store.statusMessage,
                onSyncNow: {
                    await store.syncNow(includeHistory: false)
                },
                onCancelTask: { task in
                    await cancel(task)
                },
                onApprovalResponse: { approval, status in
                    await store.respondToApproval(approvalID: approval.id, status: status)
                }
            )
        } else {
            EmptyDetailView {
                showComposer()
            }
        }
    }

    private func runRefreshLoop() async {
        await store.bootstrap()
        await store.syncNow(includeHistory: true)
        await syncLocalHistoryIfPossible()

        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            tick += 1
            await store.syncNow(includeHistory: tick % 10 == 0)
            await syncLocalHistoryIfPossible()
        }
    }

    private func syncLocalHistoryIfPossible() async {
        guard store.historySessions.isEmpty,
              !isLocalHistorySyncing,
              let companion = localHistoryCompanion,
              CodexLocalPairingStore.isTrustedKeyRegistered(for: companion.id) else {
            return
        }
        await fetchLocalHistory(from: companion, pairingCode: "", reportsErrors: false)
    }

    private func syncLocalHistoryFromDashboard() {
        guard let companion = localHistoryCompanion else {
            Task { await store.syncNow(includeHistory: true) }
            return
        }

        if isLocalHistoryPairingRequired,
           normalizedLocalHistoryPairingCode.count < CodexLocalNetwork.pairingCodeLength {
            store.recordLocalNetworkError("Enter the 6-digit pairing code shown in the Mac companion to sync history over LAN.")
            return
        }

        let pairingCode = isLocalHistoryPairingRequired ? normalizedLocalHistoryPairingCode : ""
        Task { @MainActor in
            await fetchLocalHistory(from: companion, pairingCode: pairingCode, reportsErrors: true)
        }
    }

    private func fetchLocalHistory(
        from companion: CodexLocalCompanion,
        pairingCode: String,
        reportsErrors: Bool
    ) async {
        guard !isLocalHistorySyncing else { return }
        isLocalHistorySyncing = true
        defer { isLocalHistorySyncing = false }

        do {
            let response = try await CodexLocalHistoryClient().fetch(
                limit: 120,
                pairingCode: pairingCode,
                from: companion
            )
            store.applyLocalHistoryResponse(response)
            CodexLocalPairingStore.markTrustedKeyRegistered(for: companion.id)
            localHistoryPairingCode = ""
        } catch {
            guard reportsErrors else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            store.recordLocalNetworkError("Local history sync failed: \(message)")
        }
    }

    private func cancel(_ task: CodexTask) async {
        if let localCompanion = localBrowser.companion(for: task.targetDeviceID),
           CodexLocalPairingStore.isTrustedKeyRegistered(for: localCompanion.id) {
            do {
                _ = try await CodexLocalTaskClient().cancel(taskID: task.id, to: localCompanion) { snapshot in
                    store.applyLocalNetworkSnapshot(snapshot)
                }
                return
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                store.recordLocalNetworkError("Local cancellation failed: \(message)")
            }
        }

        await store.cancelTask(taskID: task.id)
    }

    private func checkMacCompanions() {
        guard !isCheckingMacCompanions else { return }
        isCheckingMacCompanions = true

        Task {
            await store.syncNow(includeHistory: false)
            isCheckingMacCompanions = false
        }

        Task {
            try? await Task.sleep(for: .seconds(8))
            isCheckingMacCompanions = false
        }
    }

    private func showComposer(workspaceAlias: String = "default", prompt: String = "") {
        composerWorkspaceAlias = workspaceAlias.isEmpty ? "default" : workspaceAlias
        composerPrompt = prompt
        isShowingComposer = true
    }

    private func tasks(for project: CodexHistoryProject) -> [CodexTask] {
        store.tasks
            .filter { project.contains(task: $0) }
            .sorted { first, second in
                if first.updatedAt == second.updatedAt {
                    return first.createdAt > second.createdAt
                }
                return first.updatedAt > second.updatedAt
            }
    }
}

private enum SidebarItem: Hashable {
    case task(CodexTask.ID)
    case historyProject(CodexHistoryProject.ID)
    case history(CodexHistorySession.ID)
}

private struct CodexHistoryProject: Identifiable, Hashable {
    var id: String
    var workspaceRoot: String
    var displayName: String
    var sessions: [CodexHistorySession]

    var sessionCount: Int { sessions.count }
    var fullTranscriptCount: Int { sessions.filter(\.hasImportedFullTranscript).count }
    var metadataOnlyCount: Int { max(0, sessionCount - fullTranscriptCount) }
    var latestUpdatedAt: Date { sessions.map(\.updatedAt).max() ?? .distantPast }
    var latestSyncedAt: Date? { sessions.map(\.syncedAt).max() }
    var transcriptItemCount: Int { sessions.reduce(0) { $0 + $1.fullTranscriptItemCount } }

    var modelSummary: String {
        let models = Set(sessions.map(\.model).filter { !$0.isEmpty && $0 != "unknown" })
        if models.isEmpty { return "unknown" }
        if models.count == 1 { return models.first ?? "unknown" }
        return "\(models.count) models"
    }

    func contains(task: CodexTask) -> Bool {
        let taskWorkspace = Self.normalizedWorkspaceToken(task.workspaceAlias)
        guard !taskWorkspace.isEmpty else { return false }
        return workspaceMatchTokens.contains(taskWorkspace)
    }

    private var workspaceMatchTokens: Set<String> {
        var tokens = Set<String>()
        tokens.insert(Self.normalizedWorkspaceToken(displayName))
        tokens.insert(Self.normalizedWorkspaceToken(workspaceRoot))

        let rootName = URL(fileURLWithPath: workspaceRoot).lastPathComponent
        tokens.insert(Self.normalizedWorkspaceToken(rootName))

        tokens.remove("")
        return tokens
    }

    static func group(_ sessions: [CodexHistorySession]) -> [CodexHistoryProject] {
        let grouped = Dictionary(grouping: sessions) { session in
            session.workspaceRoot.isEmpty ? "unknown-workspace" : session.workspaceRoot
        }

        return grouped.map { key, sessions in
            let sortedSessions = sessions.sorted { $0.updatedAt > $1.updatedAt }
            let representative = sortedSessions.first
            return CodexHistoryProject(
                id: key,
                workspaceRoot: representative?.workspaceRoot ?? "",
                displayName: representative?.workspaceDisplayName ?? "Unknown workspace",
                sessions: sortedSessions
            )
        }
        .sorted { first, second in
            if first.latestUpdatedAt == second.latestUpdatedAt {
                return first.displayName.localizedCaseInsensitiveCompare(second.displayName) == .orderedAscending
            }
            return first.latestUpdatedAt > second.latestUpdatedAt
        }
    }

    private static func normalizedWorkspaceToken(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }
}

private struct MobileSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("Mobile.appearance") private var appearanceRaw = MobileAppearance.system.rawValue
    @AppStorage("Mobile.language") private var languageRaw = MobileLanguage.system.rawValue
    @AppStorage("Mobile.messageDensity") private var messageDensityRaw = MobileMessageDensity.compact.rawValue
    @AppStorage("Mobile.transcriptFontSize") private var transcriptFontSizeRaw = MobileTranscriptFontSize.standard.rawValue

    private var copy: MobileCopy {
        MobileCopy(rawLanguage: languageRaw)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(copy.text(.interface)) {
                    Picker(copy.text(.language), selection: $languageRaw) {
                        ForEach(MobileLanguage.allCases) { language in
                            Text(language.title).tag(language.rawValue)
                        }
                    }

                    Picker(copy.text(.appearance), selection: $appearanceRaw) {
                        ForEach(MobileAppearance.allCases) { appearance in
                            Text(copy.title(for: appearance)).tag(appearance.rawValue)
                        }
                    }
                }

                Section(copy.text(.sessionReading)) {
                    Picker(copy.text(.messageDensity), selection: $messageDensityRaw) {
                        ForEach(MobileMessageDensity.allCases) { density in
                            Text(copy.title(for: density)).tag(density.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker(copy.text(.textSize), selection: $transcriptFontSizeRaw) {
                        ForEach(MobileTranscriptFontSize.allCases) { fontSize in
                            Text(copy.title(for: fontSize)).tag(fontSize.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)

                    SettingsTranscriptPreview(
                        copy: copy,
                        density: MobileMessageDensity(rawValue: messageDensityRaw) ?? .compact,
                        fontSize: MobileTranscriptFontSize(rawValue: transcriptFontSizeRaw) ?? .standard
                    )
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(copy.text(.settings))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy.text(.done)) {
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct SettingsTranscriptPreview: View {
    let copy: MobileCopy
    let density: MobileMessageDensity
    let fontSize: MobileTranscriptFontSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: density.transcriptSpacing) {
            Text(copy.text(.preview))
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            Text(copy.text(.previewBody))
                .font(.system(size: fontSize.pointSize, weight: .regular, design: .monospaced))
                .lineSpacing(density.lineSpacing)
                .padding(.horizontal, density.bubbleHorizontalPadding)
                .padding(.vertical, density.bubbleVerticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: density.bubbleCornerRadius, style: .continuous))
        }
    }
}

private enum HistoryListFilter: String, CaseIterable, Identifiable {
    case all
    case fullTranscript

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            "All"
        case .fullTranscript:
            "Full text"
        }
    }

    var description: String {
        switch self {
        case .all:
            "Showing all imported Codex sessions."
        case .fullTranscript:
            "Only sessions whose readable user, Codex, and tool transcript text has been explicitly imported from the Mac companion appear here."
        }
    }

    func filter(_ sessions: [CodexHistorySession]) -> [CodexHistorySession] {
        switch self {
        case .all:
            sessions
        case .fullTranscript:
            sessions.filter(\.hasImportedFullTranscript)
        }
    }
}

private struct DashboardHeroCard: View {
    let taskCount: Int
    let historyCount: Int
    let fullTranscriptCount: Int
    let macCount: Int
    let backendMode: CodexCloudBackendMode
    let isSyncing: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Remote Codex")
                        .font(.caption.weight(.bold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                    Text("Mobile command deck")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .lineLimit(2)
                }

                Spacer()

                Image(systemName: isSyncing ? "arrow.triangle.2.circlepath" : "antenna.radiowaves.left.and.right")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.blue)
                    .frame(width: 42, height: 42)
                    .background(MobileTheme.pillBackground(colorScheme), in: Circle())
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    DashboardPill(icon: "terminal", text: "\(taskCount) tasks")
                    DashboardPill(icon: "clock.arrow.circlepath", text: "\(historyCount) history")
                }

                HStack(spacing: 8) {
                    DashboardPill(icon: "text.bubble.fill", text: "\(fullTranscriptCount) full")
                    DashboardPill(icon: "desktopcomputer", text: "\(macCount) Macs")
                }

                HStack(spacing: 8) {
                    DashboardPill(icon: "icloud", text: backendMode.title)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.heroGradient(colorScheme), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(MobileTheme.hairline(colorScheme))
        }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "sparkles")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.blue.opacity(colorScheme == .dark ? 0.28 : 0.16))
                .padding(18)
        }
    }
}

private struct ModeNoticeCard: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Simulator demo mode", systemImage: "wrench.and.screwdriver")
                .font(.headline.weight(.bold))
                .foregroundStyle(.orange)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button(action: retry) {
                Label("Retry CloudKit", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
        }
        .dashboardCard()
    }
}

private struct CloudSyncDiagnosticsCard: View {
    let report: CodexCloudSyncReport?
    let statusMessage: String?
    let errorMessage: String?
    let isSyncing: Bool
    let sync: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSyncing ? "arrow.triangle.2.circlepath" : statusIcon)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 30, height: 30)
                    .background(MobileTheme.tintFill(statusTint, colorScheme), in: Circle())

                VStack(alignment: .leading, spacing: 4) {
                    Text("CloudKit sync")
                        .font(.headline.weight(.bold))
                    Text(primaryMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                Spacer(minLength: 8)

                Button(action: sync) {
                    Label("Sync", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSyncing)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                DiagnosticsPill(icon: "desktopcomputer", text: "\(report?.deviceCount ?? 0) devices")
                DiagnosticsPill(icon: "terminal", text: "\(report?.taskCount ?? 0) tasks")
                DiagnosticsPill(icon: "clock.arrow.circlepath", text: "\(report?.historyCount ?? 0) history")
                DiagnosticsPill(icon: "waveform.path.ecg", text: "\(report?.eventCount ?? 0) events")
                DiagnosticsPill(icon: "hand.raised", text: "\(report?.approvalCount ?? 0) approvals")
                DiagnosticsPill(icon: "text.bubble", text: "\(report?.transcriptChunkCount ?? 0) chunks")
            }

            if let report {
                Text("Last \(report.operation.lowercased()) \(report.completedAt, style: .relative), \(report.includeHistory ? "included history" : "live records only").")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .dashboardCard()
    }

    private var primaryMessage: String {
        if isSyncing {
            return statusMessage ?? "Refreshing CloudKit records..."
        }
        if let errorMessage {
            return errorMessage
        }
        if let statusMessage {
            return statusMessage
        }
        guard let report else {
            return "No sync report yet."
        }
        return "\(report.outcome.title) on \(report.backendMode.title)."
    }

    private var statusIcon: String {
        guard let report else { return "icloud" }
        switch report.outcome {
        case .success:
            return "checkmark.icloud"
        case .failure:
            return "exclamationmark.icloud"
        }
    }

    private var statusTint: Color {
        if isSyncing {
            return .blue
        }
        guard let report else {
            return .secondary
        }
        switch report.outcome {
        case .success:
            return .green
        case .failure:
            return .orange
        }
    }
}

private struct DiagnosticsPill: View {
    let icon: String
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(MobileTheme.pillBackground(colorScheme), in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HistoryImportStatusCard: View {
    let totalCount: Int
    let fullCount: Int
    let metadataOnlyCount: Int
    let importedItemCount: Int
    let importedChunkCount: Int
    let latestMetadataSync: Date?
    let latestTranscriptSync: Date?
    @Environment(\.colorScheme) private var colorScheme

    private var fullRatio: Double {
        guard totalCount > 0 else { return 0 }
        return Double(fullCount) / Double(totalCount)
    }

    private var coveragePercent: Int {
        Int((fullRatio * 100).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "chart.bar.doc.horizontal")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.indigo)
                    .frame(width: 30, height: 30)
                    .background(MobileTheme.tintFill(.indigo, colorScheme), in: Circle())

                VStack(alignment: .leading, spacing: 4) {
                    Text("History import coverage")
                        .font(.headline.weight(.bold))
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: fullRatio)
                .tint(.indigo)

            HStack(spacing: 8) {
                DiagnosticsPill(icon: "clock.arrow.circlepath", text: "\(totalCount) metadata")
                DiagnosticsPill(icon: "text.bubble.fill", text: "\(fullCount) full")
            }

            HStack(spacing: 8) {
                DiagnosticsPill(icon: "doc.plaintext", text: "\(importedItemCount) items")
                DiagnosticsPill(icon: "square.stack.3d.up", text: "\(importedChunkCount) chunks")
            }

            VStack(alignment: .leading, spacing: 4) {
                if let latestMetadataSync {
                    Text("Metadata refreshed \(latestMetadataSync, style: .relative).")
                }
                if let latestTranscriptSync {
                    Text("Full transcript refreshed \(latestTranscriptSync, style: .relative).")
                } else if metadataOnlyCount > 0 {
                    Text("Run bulk transcript import on the Mac companion to copy readable conversation text.")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .dashboardCard()
    }

    private var summaryText: String {
        if fullCount == 0 {
            return "\(totalCount) sessions are metadata-only. Full transcript text has not been imported yet."
        }
        if metadataOnlyCount == 0 {
            return "All \(totalCount) imported sessions include readable transcript text."
        }
        return "\(coveragePercent)% of imported sessions include full transcript text; \(metadataOnlyCount) remain metadata-only."
    }
}

private struct SectionHeader: View {
    let title: String
    let count: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(MobileTheme.pillBackground(colorScheme), in: Capsule())
        }
    }
}

private struct EmptyTasksCard: View {
    let newTask: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("No tasks yet", systemImage: "sparkles.rectangle.stack")
                .font(.headline.weight(.bold))

            Text("Send a prompt to your Mac companion and watch the approval, logs, and result update here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button(action: newTask) {
                Label("Create first task", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .dashboardCard()
    }
}

private struct EmptyHistoryCard: View {
    let isLoading: Bool
    let localCompanionName: String?
    let requiresLocalPairing: Bool
    @Binding var localPairingCode: String
    let isLocalHistorySyncing: Bool
    let syncHistory: () -> Void
    let syncLocalHistory: () -> Void

    private var canSyncLocalHistory: Bool {
        !isLocalHistorySyncing
            && (!requiresLocalPairing || CodexLocalNetwork.normalizedPairingCode(localPairingCode).count == CodexLocalNetwork.pairingCodeLength)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading Mac history")
                        .font(.headline.weight(.bold))
                }

                Text("Cached sessions will appear immediately on future launches. This refresh is pulling the CloudKit history index now.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Label("No Mac history loaded", systemImage: "clock.badge.questionmark")
                    .font(.headline.weight(.bold))

                Text("Sync now to fetch imported Codex session titles, workspaces, models, and timestamps from CloudKit or a paired Mac on this network.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let localCompanionName {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()

                        Label("\(localCompanionName) is reachable over LAN", systemImage: "bolt.horizontal.icloud.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.green)

                        if requiresLocalPairing {
                            Text("Enter the 6-digit pairing code shown in the Mac companion before syncing history over signed LAN.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)

                            TextField("000000", text: $localPairingCode)
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .multilineTextAlignment(.center)
                                .padding(12)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        Button(action: syncLocalHistory) {
                            HStack(spacing: 8) {
                                if isLocalHistorySyncing {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Label(isLocalHistorySyncing ? "Syncing over LAN" : "Sync over LAN", systemImage: "bolt.horizontal")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSyncLocalHistory)
                    }
                }

                Button(action: syncHistory) {
                    Label("Sync history", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        }
        .dashboardCard()
    }
}

private struct HistoryFilterControl: View {
    @Binding var selection: String
    let totalCount: Int
    let fullCount: Int
    let metadataOnlyCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("History filter", selection: $selection) {
                Text("All (\(totalCount))").tag(HistoryListFilter.all.rawValue)
                Text("Full text (\(fullCount))").tag(HistoryListFilter.fullTranscript.rawValue)
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label("\(totalCount) total", systemImage: "clock.arrow.circlepath")
                    Label("\(fullCount) full", systemImage: "text.bubble.fill")
                }
                Label("\(metadataOnlyCount) metadata-only", systemImage: "lock.doc")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        .dashboardCard()
    }
}

private struct EmptyFilteredHistoryCard: View {
    let filter: HistoryListFilter
    let showAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline.weight(.bold))

            Text(filter.description)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if filter == .fullTranscript {
                Text("Your metadata history can still be browsed in All. To fill this view, open the Mac companion, use Full Transcript, then Import Selected or run a bulk transcript import.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button(action: showAll) {
                    Label("Show all history", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(.bordered)
            }
        }
        .dashboardCard()
    }

    private var title: String {
        switch filter {
        case .all:
            "No matching history"
        case .fullTranscript:
            "No full transcripts imported"
        }
    }

    private var icon: String {
        switch filter {
        case .all:
            "line.3.horizontal.decrease.circle"
        case .fullTranscript:
            "text.bubble"
        }
    }
}

private struct HistoryProjectRow: View {
    let project: CodexHistoryProject
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("Mobile.language") private var languageRaw = MobileLanguage.system.rawValue

    private var copy: MobileCopy {
        MobileCopy(rawLanguage: languageRaw)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.blue)
                .frame(width: 38, height: 38)
                .background(MobileTheme.tintFill(.blue, colorScheme), in: Circle())

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(project.displayName)
                        .font(.headline.weight(.semibold))
                        .lineLimit(2)

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }

                if !project.workspaceRoot.isEmpty {
                    Text(project.workspaceRoot)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 8) {
                    DiagnosticsPill(icon: "clock.arrow.circlepath", text: copy.sessions(project.sessionCount))
                    DiagnosticsPill(icon: "text.bubble.fill", text: copy.full(project.fullTranscriptCount))
                }

                HStack(spacing: 8) {
                    DiagnosticsPill(icon: "lock.doc", text: copy.metadata(project.metadataOnlyCount))
                    DiagnosticsPill(icon: "cpu", text: project.modelSummary)
                }

                Text("Updated \(project.latestUpdatedAt, style: .relative)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .dashboardCard()
        .accessibilityElement(children: .combine)
    }
}

private struct HistorySessionRow: View {
    let session: CodexHistorySession
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(session.workspaceDisplayName, systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if session.hasImportedFullTranscript {
                    FullTranscriptBadge(itemCount: session.fullTranscriptItemCount)
                } else {
                    MetadataOnlyBadge()
                }

                Text(session.model)
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(MobileTheme.tintFill(.blue, colorScheme), in: Capsule())
            }

            Text(session.title)
                .font(.headline.weight(.semibold))
                .lineLimit(2)

            HStack(spacing: 10) {
                Text(session.updatedAt, style: .relative)
                Text(session.shortSessionID)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .dashboardCard()
    }
}

private struct HistoryProjectDetailView: View {
    let project: CodexHistoryProject
    let tasks: [CodexTask]
    let latestEvent: (CodexTask) -> CodexTaskEvent?
    let selectSession: (CodexHistorySession) -> Void
    let selectTask: (CodexTask) -> Void
    let newTask: (CodexHistoryProject) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("Mobile.language") private var languageRaw = MobileLanguage.system.rawValue

    private var copy: MobileCopy {
        MobileCopy(rawLanguage: languageRaw)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header
                summaryCard
                if !tasks.isEmpty {
                    projectTasks
                }
                sessionsList
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .background(MobileTheme.screenBackground(colorScheme))
        .navigationTitle(project.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MobileTheme.screenBackground(colorScheme), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                Text(copy.text(.project))
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(MobileTheme.tintFill(.blue, colorScheme), in: Capsule())

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "clock")
                    Text(project.latestUpdatedAt, style: .relative)
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                Text(project.displayName)
                    .font(.system(size: 32, weight: .black, design: .rounded))
                    .lineLimit(3)

                if !project.workspaceRoot.isEmpty {
                    Text(project.workspaceRoot)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    HistoryMetaPill(icon: "clock.arrow.circlepath", text: copy.sessions(project.sessionCount))
                    HistoryMetaPill(icon: "cpu", text: project.modelSummary)
                }

                Button {
                    newTask(project)
                } label: {
                    Label(copy.text(.newTaskWorkspaceLabel), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.heroGradient(colorScheme, first: .cyan, second: .blue), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(MobileTheme.hairline(colorScheme))
        }
    }

    private var summaryCard: some View {
        HistoryInfoCard(icon: "chart.bar.doc.horizontal", title: copy.text(.projectCoverage), tint: .indigo) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    DiagnosticsPill(icon: "text.bubble.fill", text: copy.full(project.fullTranscriptCount))
                    DiagnosticsPill(icon: "lock.doc", text: copy.metadata(project.metadataOnlyCount))
                }

                HStack(spacing: 8) {
                    DiagnosticsPill(icon: "doc.plaintext", text: copy.items(project.transcriptItemCount))
                    DiagnosticsPill(icon: "clock", text: copy.sessions(project.sessionCount))
                }

                if let latestSyncedAt = project.latestSyncedAt {
                    Text("Latest metadata sync \(latestSyncedAt, style: .relative).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sessionsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(copy.text(.sessions), systemImage: "list.bullet.rectangle")
                .font(.headline.weight(.bold))
                .foregroundStyle(.blue)

            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(project.sessions) { session in
                    Button {
                        selectSession(session)
                    } label: {
                        HistorySessionRow(session: session)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var projectTasks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(copy.text(.tasks), systemImage: "checklist")
                .font(.headline.weight(.bold))
                .foregroundStyle(.blue)

            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(tasks) { task in
                    Button {
                        selectTask(task)
                    } label: {
                        TaskRow(task: task, latestEvent: latestEvent(task))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}


private struct FullTranscriptBadge: View {
    let itemCount: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(itemCount > 0 ? "\(itemCount) items" : "Full", systemImage: "text.bubble.fill")
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(.indigo)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(MobileTheme.tintFill(.indigo, colorScheme), in: Capsule())
            .accessibilityLabel("Full transcript imported")
    }
}

private struct MetadataOnlyBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label("Metadata", systemImage: "lock.doc")
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(MobileTheme.pillBackground(colorScheme), in: Capsule())
            .accessibilityLabel("Metadata only")
    }
}

private struct HistorySessionDetailView: View {
    private static let transcriptPageSize = 160

    let session: CodexHistorySession
    let store: CodexCloudStore
    let localCompanions: [CodexLocalCompanion]
    let newTask: (CodexHistorySession) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("Mobile.messageDensity") private var messageDensityRaw = MobileMessageDensity.compact.rawValue
    @AppStorage("Mobile.transcriptFontSize") private var transcriptFontSizeRaw = MobileTranscriptFontSize.standard.rawValue
    @AppStorage("Mobile.language") private var languageRaw = MobileLanguage.system.rawValue
    @State private var isLoadingTranscript = false
    @State private var localTranscriptPairingCode = ""
    @State private var transcriptErrorMessage: String?
    @State private var transcriptSearchText = ""
    @State private var visibleTranscriptItemLimit = Self.transcriptPageSize
    @State private var expandedTranscriptItemIDs: Set<CodexHistoryTranscriptItem.ID> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: messageDensity.sectionSpacing) {
                header
                transcriptCard
                metadataCard
                privacyCard
            }
            .padding(.horizontal, messageDensity.pageHorizontalPadding)
            .padding(.vertical, messageDensity.pageVerticalPadding)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .background(MobileTheme.screenBackground(colorScheme))
        .navigationTitle(copy.text(.history))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MobileTheme.screenBackground(colorScheme), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task(id: session.id) {
            await loadTranscript()
        }
        .onChange(of: session.id) { _, _ in
            transcriptSearchText = ""
            localTranscriptPairingCode = ""
            visibleTranscriptItemLimit = Self.transcriptPageSize
            expandedTranscriptItemIDs = []
        }
        .onChange(of: localTranscriptPairingCode) { _, newValue in
            let normalized = CodexLocalNetwork.normalizedPairingCode(newValue)
            if normalized != newValue {
                localTranscriptPairingCode = normalized
            }
        }
        .onChange(of: trimmedTranscriptSearchText) { _, _ in
            visibleTranscriptItemLimit = Self.transcriptPageSize
            expandedTranscriptItemIDs = []
        }
    }

    private var transcriptItems: [CodexHistoryTranscriptItem] {
        store.transcriptItems(for: session.id)
    }

    private var trimmedTranscriptSearchText: String {
        transcriptSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredTranscriptItems: [CodexHistoryTranscriptItem] {
        let query = trimmedTranscriptSearchText
        guard !query.isEmpty else { return transcriptItems }
        return transcriptItems.filter { item in
            item.text.localizedCaseInsensitiveContains(query)
                || item.role.title.localizedCaseInsensitiveContains(query)
                || (item.phase?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var visibleTranscriptItems: [CodexHistoryTranscriptItem] {
        Array(filteredTranscriptItems.prefix(visibleTranscriptItemLimit))
    }

    private var hiddenTranscriptItemCount: Int {
        max(0, filteredTranscriptItems.count - visibleTranscriptItems.count)
    }

    private var shouldShowMoreTranscriptItems: Bool {
        hiddenTranscriptItemCount > 0
    }

    private var visibleExpandedTranscriptItemCount: Int {
        visibleTranscriptItems.reduce(0) { count, item in
            count + (expandedTranscriptItemIDs.contains(item.id) ? 1 : 0)
        }
    }

    private var hasCollapsedVisibleTranscriptItems: Bool {
        visibleExpandedTranscriptItemCount < visibleTranscriptItems.count
    }

    private var isFilteringTranscript: Bool {
        !trimmedTranscriptSearchText.isEmpty
    }

    private var messageDensity: MobileMessageDensity {
        MobileMessageDensity(rawValue: messageDensityRaw) ?? .compact
    }

    private var transcriptFontSize: MobileTranscriptFontSize {
        MobileTranscriptFontSize(rawValue: transcriptFontSizeRaw) ?? .standard
    }

    private var copy: MobileCopy {
        MobileCopy(rawLanguage: languageRaw)
    }

    private var localTranscriptCompanion: CodexLocalCompanion? {
        localCompanions.first { $0.id == session.sourceDeviceID && $0.supportsTranscriptSync }
    }

    private var isLocalTranscriptPairingRequired: Bool {
        guard let localTranscriptCompanion else { return false }
        return !CodexLocalPairingStore.isTrustedKeyRegistered(for: localTranscriptCompanion.id)
    }

    private var normalizedLocalTranscriptPairingCode: String {
        CodexLocalNetwork.normalizedPairingCode(localTranscriptPairingCode)
    }

    private var canLoadLocalTranscript: Bool {
        !isLoadingTranscript
            && localTranscriptCompanion != nil
            && (!isLocalTranscriptPairingRequired || normalizedLocalTranscriptPairingCode.count == CodexLocalNetwork.pairingCodeLength)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: messageDensity == .compact ? 6 : 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(copy.text(.imported))
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(MobileTheme.tintFill(.blue, colorScheme), in: Capsule())

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "clock")
                    Text(session.updatedAt, style: .relative)
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: messageDensity == .compact ? 6 : 10) {
                Text(session.title)
                    .font(.system(size: messageDensity == .compact ? 18 : 30, weight: .black, design: .rounded))
                    .lineLimit(messageDensity == .compact ? 2 : 3)

                VStack(alignment: .leading, spacing: messageDensity == .compact ? 4 : 8) {
                    HStack(spacing: 8) {
                        HistoryMetaPill(icon: "folder", text: session.workspaceDisplayName)
                        HistoryMetaPill(icon: "cpu", text: session.model)
                    }
                    HStack(spacing: 8) {
                        if session.hasImportedFullTranscript {
                            HistoryMetaPill(icon: "text.bubble.fill", text: "\(session.fullTranscriptItemCount) items")
                            HistoryMetaPill(icon: "square.stack.3d.up", text: "\(session.fullTranscriptChunkCount) chunks")
                        } else {
                            HistoryMetaPill(icon: "lock.doc", text: "Metadata only")
                        }
                    }
                }

                Button {
                    newTask(session)
                } label: {
                    Label(copy.text(.newTaskWorkspaceLabel), systemImage: "plus")
                        .font(messageDensity == .compact ? .caption.weight(.semibold) : .body)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(messageDensity == .compact ? 8 : 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileTheme.heroGradient(colorScheme, first: .cyan, second: .blue), in: RoundedRectangle(cornerRadius: messageDensity == .compact ? 12 : 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: messageDensity == .compact ? 12 : 28, style: .continuous)
                    .strokeBorder(MobileTheme.hairline(colorScheme))
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.blue.opacity(colorScheme == .dark ? 0.34 : 0.24))
                    .padding(messageDensity == .compact ? 8 : 18)
            }
        }
    }

    private var metadataCard: some View {
        HistoryInfoCard(icon: "list.bullet.rectangle", title: copy.text(.sessionMetadata), tint: .blue) {
            VStack(alignment: .leading, spacing: 12) {
                HistoryDetailRow(label: copy.text(.workspacePath), value: session.workspaceRoot.isEmpty ? "Unknown" : session.workspaceRoot)
                HistoryDetailRow(label: copy.text(.sessionID), value: session.codexSessionID)
                HistoryDetailRow(label: copy.text(.sourceMac), value: session.sourceDeviceID)
                HistoryDetailRow(label: copy.text(.created), value: session.createdAt.formatted(date: .abbreviated, time: .shortened))
                HistoryDetailRow(label: copy.text(.lastUpdated), value: session.updatedAt.formatted(date: .abbreviated, time: .shortened))
                HistoryDetailRow(label: copy.text(.synced), value: session.syncedAt.formatted(date: .abbreviated, time: .shortened))
                HistoryDetailRow(label: copy.text(.transcript), value: transcriptMetadataSummary)
                if let fullTranscriptSyncedAt = session.fullTranscriptSyncedAt {
                    HistoryDetailRow(label: copy.text(.transcriptSynced), value: fullTranscriptSyncedAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .padding(12)
            .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var transcriptCard: some View {
        HistoryInfoCard(icon: "bubble.left.and.text.bubble.right", title: copy.text(.fullTranscript), tint: .indigo) {
            transcriptContent
        }
    }

    @ViewBuilder
    private var transcriptContent: some View {
        if isLoadingTranscript && transcriptItems.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(copy.text(.checkingTranscript))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else if let transcriptErrorMessage {
            VStack(alignment: .leading, spacing: 10) {
                Label(transcriptErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)

                Button {
                    Task { await loadTranscript(force: true) }
                } label: {
                    Label(copy.text(.retryTranscriptDownload), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        } else if session.hasImportedFullTranscript && transcriptItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(copy.text(.transcriptMarkedNoChunks))
                    .font(.headline.weight(.semibold))
                Text("Expected \(session.fullTranscriptItemCount) readable items in \(session.fullTranscriptChunkCount) CloudKit chunks. Try syncing again; if it still stays empty, re-run transcript import on the Mac companion.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Button {
                    Task { await loadTranscript(force: true) }
                } label: {
                    Label(copy.text(.checkTranscriptAgain), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)

                localTranscriptControls
            }
        } else if transcriptItems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(copy.text(.metadataOnlySession))
                    .font(.headline.weight(.semibold))
                Text(copy.text(.metadataOnlySessionBody))
                    .font(.subheadline)
                .foregroundStyle(.secondary)

                localTranscriptControls
            }
        } else {
            VStack(alignment: .leading, spacing: messageDensity.transcriptSpacing) {
                Text(transcriptSummaryText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                transcriptSearchField
                if !filteredTranscriptItems.isEmpty {
                    transcriptExpansionControls
                }

                if filteredTranscriptItems.isEmpty {
                    ContentUnavailableView(
                        copy.text(.noTranscriptMatches),
                        systemImage: "magnifyingglass",
                        description: Text(copy.text(.noTranscriptMatchesDescription))
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(visibleTranscriptItems) { item in
                        HistoryTranscriptBubble(
                            item: item,
                            density: messageDensity,
                            fontSize: transcriptFontSize,
                            isExpanded: expandedTranscriptItemIDs.contains(item.id)
                        ) {
                            toggleTranscriptItem(item.id)
                        }
                    }

                    if shouldShowMoreTranscriptItems {
                        Button {
                            visibleTranscriptItemLimit += Self.transcriptPageSize
                        } label: {
                            Label("Load \(min(Self.transcriptPageSize, hiddenTranscriptItemCount)) more", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 6)
                    }
                }
            }
        }
    }

    private var transcriptExpansionControls: some View {
        HStack(spacing: 8) {
            Button {
                expandVisibleTranscriptItems()
            } label: {
                Label("Expand shown", systemImage: "chevron.down.square")
            }
            .disabled(visibleTranscriptItems.isEmpty || !hasCollapsedVisibleTranscriptItems)

            Button {
                expandedTranscriptItemIDs = []
            } label: {
                Label("Collapse all", systemImage: "chevron.up.square")
            }
            .disabled(expandedTranscriptItemIDs.isEmpty)

            Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private var localTranscriptControls: some View {
        if let localTranscriptCompanion {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                    .padding(.vertical, 2)

                Label("\(localTranscriptCompanion.name) can provide this transcript over LAN", systemImage: "bolt.horizontal.icloud.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.green)

                if isLocalTranscriptPairingRequired {
                    Text("Enter the 6-digit pairing code shown in the Mac companion before loading the transcript over signed LAN.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    TextField("000000", text: $localTranscriptPairingCode)
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    Task { await loadTranscriptOverLAN(reportsErrors: true) }
                } label: {
                    HStack(spacing: 8) {
                        if isLoadingTranscript {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Label(isLoadingTranscript ? "Loading over LAN" : "Load over LAN", systemImage: "bolt.horizontal")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canLoadLocalTranscript)
            }
        }
    }

    private var transcriptSummaryText: String {
        if isFilteringTranscript {
            "Showing \(visibleTranscriptItems.count) collapsed rows from \(filteredTranscriptItems.count) matches."
        } else if shouldShowMoreTranscriptItems {
            "Showing \(visibleTranscriptItems.count) collapsed rows from \(transcriptItems.count) readable transcript items."
        } else {
            "\(transcriptItems.count) readable transcript items imported as collapsed rows."
        }
    }

    private var transcriptMetadataSummary: String {
        guard session.hasImportedFullTranscript else {
            return "Metadata only"
        }
        return "\(session.fullTranscriptItemCount) items / \(session.fullTranscriptChunkCount) chunks"
    }

    private var transcriptSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField(copy.text(.searchTranscript), text: $transcriptSearchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !transcriptSearchText.isEmpty {
                Button {
                    transcriptSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear transcript search")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, messageDensity == .compact ? 8 : 12)
        .padding(.vertical, messageDensity == .compact ? 5 : 10)
        .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: messageDensity == .compact ? 10 : 14, style: .continuous))
    }

    private var privacyCard: some View {
        HistoryInfoCard(icon: "lock.icloud", title: copy.text(.privacyBoundary), tint: .green) {
            Text(copy.text(.privacyBoundaryBody))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func loadTranscript(force: Bool = false) async {
        transcriptErrorMessage = nil
        guard force || transcriptItems.isEmpty else { return }

        if localTranscriptCompanion != nil, !isLocalTranscriptPairingRequired {
            let didLoadLocally = await loadTranscriptOverLAN(reportsErrors: false)
            if didLoadLocally {
                return
            }
        }

        guard session.hasImportedFullTranscript else { return }
        isLoadingTranscript = true
        let didLoad = await store.syncHistoryTranscript(for: session)
        isLoadingTranscript = false

        if !didLoad, store.transcriptItems(for: session.id).isEmpty {
            transcriptErrorMessage = store.lastErrorMessage ?? "Could not load the transcript right now."
        }
    }

    @discardableResult
    private func loadTranscriptOverLAN(reportsErrors: Bool) async -> Bool {
        guard let localTranscriptCompanion else { return false }
        if isLocalTranscriptPairingRequired,
           normalizedLocalTranscriptPairingCode.count < CodexLocalNetwork.pairingCodeLength {
            if reportsErrors {
                transcriptErrorMessage = "Enter the 6-digit pairing code shown in the Mac companion to load this transcript over LAN."
            }
            return false
        }

        isLoadingTranscript = true
        defer { isLoadingTranscript = false }

        do {
            let response = try await CodexLocalTranscriptClient().fetch(
                session: session,
                pairingCode: isLocalTranscriptPairingRequired ? normalizedLocalTranscriptPairingCode : "",
                from: localTranscriptCompanion
            )
            store.applyLocalTranscriptResponse(response)
            CodexLocalPairingStore.markTrustedKeyRegistered(for: localTranscriptCompanion.id)
            localTranscriptPairingCode = ""
            transcriptErrorMessage = nil
            return true
        } catch {
            guard reportsErrors else { return false }
            transcriptErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }

    private func toggleTranscriptItem(_ itemID: CodexHistoryTranscriptItem.ID) {
        if expandedTranscriptItemIDs.contains(itemID) {
            expandedTranscriptItemIDs.remove(itemID)
        } else {
            expandedTranscriptItemIDs.insert(itemID)
        }
    }

    private func expandVisibleTranscriptItems() {
        expandedTranscriptItemIDs.formUnion(visibleTranscriptItems.map(\.id))
    }
}

private struct HistoryTranscriptBubble: View {
    private static let maxCollapsedTextCharacters = 6_000
    private static let previewCharacterLimit = 180

    let item: CodexHistoryTranscriptItem
    let density: MobileMessageDensity
    let fontSize: MobileTranscriptFontSize
    let isExpanded: Bool
    let toggleExpansion: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isLongTextExpanded = false

    var body: some View {
        if density == .compact {
            compactBody
        } else {
            bubbleBody
        }
    }

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 3) {
            transcriptHeader
            transcriptBody
        }
        .padding(.horizontal, density.bubbleHorizontalPadding)
        .padding(.vertical, density.bubbleVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MobileTheme.hairline(colorScheme))
                .frame(height: 0.5)
        }
    }

    private var bubbleBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            transcriptHeader
            transcriptBody
        }
        .padding(.horizontal, density.bubbleHorizontalPadding)
        .padding(.vertical, density.bubbleVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: density.bubbleCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: density.bubbleCornerRadius, style: .continuous)
                .strokeBorder(colorScheme == .dark ? tint.opacity(0.18) : tint.opacity(0.10))
        }
    }

    private var transcriptHeader: some View {
        Button(action: toggleExpansion) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: isExpanded ? "chevron.down.circle.fill" : "chevron.right.circle")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)

                Label(item.role.title, systemImage: icon)
                    .font((density == .compact ? Font.caption2 : Font.caption).weight(.bold))
                    .foregroundStyle(tint)

                if let phase = item.phase, !phase.isEmpty {
                    Text(phase)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(item.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse transcript item" : "Expand transcript item")
    }

    @ViewBuilder
    private var transcriptBody: some View {
        if isExpanded {
            Text(displayText)
                .font(.system(size: fontSize.pointSize, weight: .regular, design: .monospaced))
                .foregroundStyle(.primary)
                .lineSpacing(density.lineSpacing)
                .textSelection(.enabled)

            truncationToggle
        } else {
            Text(previewText)
                .font(.system(size: max(10.5, fontSize.pointSize - 1), weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(density == .compact ? 1 : 2)
        }
    }

    private var icon: String {
        switch item.role {
        case .user:
            "person.crop.circle"
        case .assistant:
            "sparkles"
        case .tool:
            "terminal"
        }
    }

    private var tint: Color {
        switch item.role {
        case .user:
            .blue
        case .assistant:
            .green
        case .tool:
            .orange
        }
    }

    private var background: Color {
        switch item.role {
        case .tool:
            MobileTheme.insetBackground(colorScheme)
        default:
            tint.opacity(colorScheme == .dark ? 0.16 : 0.10)
        }
    }

    private var displayText: String {
        guard shouldCollapseText else { return item.text }
        let endIndex = item.text.index(item.text.startIndex, offsetBy: Self.maxCollapsedTextCharacters)
        return String(item.text[..<endIndex])
    }

    private var previewText: String {
        let normalizedText = item.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedText.isEmpty else { return "Empty transcript item" }
        guard normalizedText.count > Self.previewCharacterLimit else { return normalizedText }
        let endIndex = normalizedText.index(normalizedText.startIndex, offsetBy: Self.previewCharacterLimit)
        return String(normalizedText[..<endIndex]) + "..."
    }

    private var isLongText: Bool {
        item.text.count > Self.maxCollapsedTextCharacters
    }

    private var shouldCollapseText: Bool {
        isLongText && !isLongTextExpanded
    }

    @ViewBuilder
    private var truncationToggle: some View {
        if isLongText {
            Button {
                isLongTextExpanded.toggle()
            } label: {
                Label(
                    isLongTextExpanded ? "Collapse long output" : "Show full output (\(item.text.count) chars)",
                    systemImage: isLongTextExpanded ? "chevron.up.circle" : "chevron.down.circle"
                )
            }
            .font(.caption2.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
    }
}

private struct HistoryInfoCard<Content: View>: View {
    var icon: String
    var title: String
    var tint: Color
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon)
                .font(.headline.weight(.bold))
                .foregroundStyle(tint)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(MobileTheme.hairline(colorScheme))
        }
    }
}

private struct HistoryDetailRow: View {
    var label: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.bold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HistoryMetaPill: View {
    var icon: String
    var text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(MobileTheme.pillBackground(colorScheme), in: Capsule())
    }
}

private struct EmptyMacCompanionCard: View {
    let isSyncing: Bool
    let sync: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Mac companion not found", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                .font(.headline.weight(.bold))
                .foregroundStyle(.orange)

            Text("Open the macOS companion so it can register this iCloud account, then keep it running while you send tasks.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                CompanionStepRow(icon: "macwindow", text: "Run CodexMacCompanion on your Mac")
                CompanionStepRow(icon: "person.icloud", text: "Use the same iCloud account")
            }

            Button(action: sync) {
                HStack(spacing: 8) {
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(isSyncing ? "Checking..." : "Check again")
                }
                .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(isSyncing)
        }
        .dashboardCard()
    }
}

private struct LocalRelayStatusCard: View {
    let companions: [CodexLocalCompanion]
    let isBrowsing: Bool
    let statusMessage: String?
    @Environment(\.colorScheme) private var colorScheme

    private var localCount: Int {
        companions.count
    }

    private var dryRunCount: Int {
        companions.filter(\.supportsImmediateLocalTasks).count
    }

    private var cliCount: Int {
        companions.filter(\.supportsLocalCLI).count
    }

    private var historyCount: Int {
        companions.filter(\.supportsHistorySync).count
    }

    private var transcriptCount: Int {
        companions.filter(\.supportsTranscriptSync).count
    }

    private var title: String {
        if localCount == 0 {
            return "Local relay"
        }
        if cliCount > 0 && dryRunCount == 0 {
            return "Local CLI ready"
        }
        if cliCount > 0 && dryRunCount > 0 {
            return "Local relay mixed"
        }
        return "Local relay ready"
    }

    private var detail: String {
        if localCount > 0 {
            let dryRunText = dryRunCount == 0 ? nil : "\(dryRunCount) dry-run"
            let cliText = cliCount == 0 ? nil : "\(cliCount) CLI"
            let historyText = historyCount == 0 ? nil : "\(historyCount) history"
            let transcriptText = transcriptCount == 0 ? nil : "\(transcriptCount) transcript"
            let modeText = [dryRunText, cliText, historyText, transcriptText].compactMap(\.self).joined(separator: ", ")
            return "\(localCount) Mac companion\(localCount == 1 ? "" : "s") reachable on this network\(modeText.isEmpty ? "" : ": \(modeText)"). New tasks and supported history loads can use signed LAN when available, then fall back to CloudKit."
        }
        return statusMessage ?? "Looking for Mac companions advertised on this Wi-Fi network."
    }

    private var icon: String {
        if localCount == 0 {
            return "network"
        }
        if cliCount > 0 && dryRunCount == 0 {
            return "terminal.fill"
        }
        return "bolt.horizontal.icloud.fill"
    }

    private var tint: Color {
        localCount > 0 ? .green : .blue
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.headline)
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(MobileTheme.tintFill(tint, colorScheme), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.headline.weight(.bold))
                    if isBrowsing && localCount == 0 {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)
        }
        .dashboardCard()
    }
}

private struct CompanionStepRow: View {
    let icon: String
    let text: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
    }
}

private struct EmptyDetailView: View {
    let newTask: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            MobileTheme.screenBackground(colorScheme).ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "iphone.and.arrow.forward")
                    .font(.system(size: 46, weight: .semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 86, height: 86)
                    .background(MobileTheme.tintFill(.blue, colorScheme), in: Circle())

                Text("Ready when your Mac is")
                    .font(.title2.weight(.bold))

                Text("Pair a Mac companion, then send a Codex task through CloudKit.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)

                Button(action: newTask) {
                    Label("New task", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }
}

private struct TaskRow: View {
    let task: CodexTask
    let latestEvent: CodexTaskEvent?

    private var latestActivity: TaskRowActivity? {
        TaskRowActivity.latest(task: task, latestEvent: latestEvent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(task.workspaceAlias, systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                StatusBadge(status: task.status)
            }

            Text(task.prompt)
                .font(.headline.weight(.semibold))
                .lineLimit(2)

            if let latestActivity {
                HStack(alignment: .top, spacing: 6) {
                    if task.status == .running {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: latestActivity.kind.rowIcon)
                            .foregroundStyle(latestActivity.kind.rowTint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(latestActivity.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text(latestActivity.createdAt, style: .relative)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            } else {
                Text(task.updatedAt, style: .relative)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .dashboardCard()
    }
}

private struct TaskRowActivity {
    let kind: TaskEventKind
    let message: String
    let createdAt: Date

    static func latest(task: CodexTask, latestEvent: CodexTaskEvent?) -> TaskRowActivity? {
        if shouldShowStatusFallback(for: task, latestEvent: latestEvent) {
            return TaskRowActivity(
                kind: task.status == .failed ? .error : .status,
                message: fallbackMessage(for: task.status),
                createdAt: task.updatedAt
            )
        }
        guard let latestEvent else { return nil }
        return TaskRowActivity(
            kind: latestEvent.kind,
            message: latestEvent.message,
            createdAt: latestEvent.createdAt
        )
    }

    private static func shouldShowStatusFallback(for task: CodexTask, latestEvent: CodexTaskEvent?) -> Bool {
        switch task.status {
        case .queued:
            return latestEvent == nil
        case .running, .needsApproval, .done, .failed, .cancelled:
            guard let latestEvent else { return true }
            return task.updatedAt.timeIntervalSince(latestEvent.createdAt) > 2
        }
    }

    private static func fallbackMessage(for status: CodexTaskStatus) -> String {
        switch status {
        case .queued:
            "Task queued for Mac companion."
        case .running:
            "Running. Waiting for helper activity."
        case .needsApproval:
            "Waiting for approval."
        case .done:
            "Status changed to Done."
        case .failed:
            "Task failed, but the final error event was not synced."
        case .cancelled:
            "Status changed to Cancelled."
        }
    }
}

private extension TaskEventKind {
    var rowIcon: String {
        switch self {
        case .status: "arrow.triangle.2.circlepath"
        case .log: "terminal"
        case .error: "exclamationmark.triangle"
        case .approvalRequest: "hand.raised"
        }
    }

    var rowTint: Color {
        switch self {
        case .status: .blue
        case .log: .secondary
        case .error: .red
        case .approvalRequest: .orange
        }
    }
}

private struct DeviceRow: View {
    let device: CodexDevice
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "macbook.and.iphone")
                .font(.headline)
                .foregroundStyle(.blue)
                .frame(width: 38, height: 38)
                .background(MobileTheme.tintFill(.blue, colorScheme), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(device.name)
                    .font(.headline.weight(.semibold))
                    .lineLimit(1)
                Text("Seen \(device.lastSeenAt, style: .relative)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .dashboardCard()
    }
}

private struct DashboardPill: View {
    let icon: String
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(MobileTheme.pillBackground(colorScheme), in: Capsule())
    }
}

private struct ErrorToast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.red.gradient, in: Capsule())
            .padding()
    }
}

struct StatusBadge: View {
    let status: CodexTaskStatus
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(status.title)
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }

    private var foreground: Color {
        switch status {
        case .queued: .orange
        case .running: .blue
        case .needsApproval: .purple
        case .done: .green
        case .failed: .red
        case .cancelled: .secondary
        }
    }

    private var background: Color {
        foreground.opacity(colorScheme == .dark ? 0.22 : 0.14)
    }
}

private extension CodexHistorySession {
    var workspaceDisplayName: String {
        let name = URL(fileURLWithPath: workspaceRoot).lastPathComponent
        return name.isEmpty ? "Unknown workspace" : name
    }

    var shortSessionID: String {
        String(codexSessionID.prefix(8))
    }
}

private extension View {
    func listCardRow() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    func dashboardCard() -> some View {
        mobileCard()
    }
}
