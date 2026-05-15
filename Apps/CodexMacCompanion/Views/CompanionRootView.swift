import SwiftUI

struct CompanionRootView: View {
    private static let localSnapshotCacheLimit = 50

    var store: CodexCloudStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var agent: CompanionAgent?
    @State private var helperService = CodexHelperServiceController()
    @State private var localServer = CodexLocalCompanionServer()
    @State private var localPairingCode = CodexLocalNetwork.makePairingCode()
    @State private var pairedLocalControllerCount = CodexLocalPairedControllerStore.pairedControllerCount
    @State private var localCancellationFlags: [String: CodexTaskCancellationFlag] = [:]
    @State private var latestLocalSnapshots: [String: CodexLocalTaskSnapshot] = [:]
    @State private var localTaskSourceDeviceIDs: [String: String] = [:]
    @State private var helperRuntimeStatus: CodexBackgroundAgentStatus?
    @State private var helperRuntimeStatusError: String?
    @State private var pendingHelperAction: HelperServiceAction?
    @State private var historyImportState = HistoryImportState.idle
    @State private var transcriptImportState = TranscriptImportState.idle
    @State private var transcriptImportTask: Task<Void, Never>?
    @State private var failedTranscriptImports: [TranscriptImportFailure] = []
    @State private var selectedTranscriptSessionID: CodexHistorySession.ID?
    @State private var selectedTaskID: CodexTask.ID?
    @State private var backgroundAgentConfigMessage: String?
    @State private var isEditingExecutorSettings = false
    @State private var draftExecutionModeRaw = CodexExecutionMode.dryRun.rawValue
    @State private var draftCodexPath = CompanionExecutorConfiguration.defaultCodexPath
    @State private var draftWorkspaceRoot = CompanionExecutorConfiguration.defaultWorkspaceRoot
    @State private var draftSandboxModeRaw = CodexCLISandboxMode.readOnly.rawValue
    @AppStorage("Companion.transcriptImportScope") private var transcriptImportScopeRaw = TranscriptImportScope.recent7Days.rawValue
    @AppStorage("Companion.executionMode") private var executionModeRaw = CodexExecutionMode.dryRun.rawValue
    @AppStorage("Companion.codexPath") private var codexPath = CompanionExecutorConfiguration.defaultCodexPath
    @AppStorage("Companion.workspaceRoot") private var workspaceRoot = CompanionExecutorConfiguration.defaultWorkspaceRoot
    @AppStorage("Companion.sandboxMode") private var sandboxModeRaw = CodexCLISandboxMode.readOnly.rawValue

    private var executorConfiguration: CompanionExecutorConfiguration {
        CompanionExecutorConfiguration(
            executionMode: CodexExecutionMode(rawValue: executionModeRaw) ?? .dryRun,
            codexPath: codexPath,
            workspaceRoot: workspaceRoot,
            sandboxMode: CodexCLISandboxMode(rawValue: sandboxModeRaw) ?? .readOnly
        )
    }

    private var displayedExecutorModeRaw: String {
        isEditingExecutorSettings ? draftExecutionModeRaw : executionModeRaw
    }

    private var displayedExecutorMode: CodexExecutionMode {
        CodexExecutionMode(rawValue: displayedExecutorModeRaw) ?? .dryRun
    }

    private var executorModeSelection: Binding<String> {
        Binding {
            displayedExecutorModeRaw
        } set: { newValue in
            guard isEditingExecutorSettings else { return }
            draftExecutionModeRaw = newValue
        }
    }

    private var executorSandboxSelection: Binding<String> {
        Binding {
            isEditingExecutorSettings ? draftSandboxModeRaw : sandboxModeRaw
        } set: { newValue in
            guard isEditingExecutorSettings else { return }
            draftSandboxModeRaw = newValue
        }
    }

    private var hasExecutorDraftChanges: Bool {
        draftExecutionModeRaw != executionModeRaw
            || draftCodexPath != codexPath
            || draftWorkspaceRoot != workspaceRoot
            || draftSandboxModeRaw != sandboxModeRaw
    }

    private var supportsLocalCodexCLIRelay: Bool {
        executorConfiguration.executionMode == .codexCLI && helperService.state == .enabled
    }

    private var selectedTranscriptSession: CodexHistorySession? {
        if let selectedTranscriptSessionID,
           let session = store.historySessions.first(where: { $0.id == selectedTranscriptSessionID }) {
            return session
        }
        return store.historySessions.first
    }

    private var transcriptSessionSelection: Binding<CodexHistorySession.ID?> {
        Binding {
            selectedTranscriptSession?.id
        } set: { selectedTranscriptSessionID = $0 }
    }

    private var transcriptImportScope: TranscriptImportScope {
        TranscriptImportScope(rawValue: transcriptImportScopeRaw) ?? .recent7Days
    }

    private var isHistoryImportDisabled: Bool {
        historyImportState.isImporting || transcriptImportState.isImporting
    }

    private var localRelayDescription: String {
        switch executorConfiguration.executionMode {
        case .dryRun:
            "Advertises this Mac on the local network so nearby iPhone and iPad devices can send signed dry-run tasks without waiting for CloudKit."
        case .codexCLI:
            if supportsLocalCodexCLIRelay {
                "Advertises this Mac on the local network so paired iPhone and iPad devices can approve one Codex CLI task before sending it over signed LAN."
            } else {
                "Advertises this Mac on the local network. Register and enable the helper before nearby controllers can use local Codex CLI."
            }
        }
    }

    private var runningTasks: [CodexTask] {
        store.tasks.filter { $0.status == .running }
    }

    private var focusedTask: CodexTask? {
        if let selectedTaskID,
           let task = store.tasks.first(where: { $0.id == selectedTaskID }) {
            return task
        }

        return runningTasks.first ?? store.tasks.first
    }

    private var preflightChecks: [CompanionPreflightCheck] {
        [
            cloudKitPreflightCheck,
            localNetworkPreflightCheck,
            pollingPreflightCheck,
            helperPreflightCheck,
            backgroundConfigurationPreflightCheck
        ] + executorPreflightChecks
    }

    var body: some View {
        NavigationSplitView {
            List {
                Section("Companion") {
                    Label(DeviceIdentity.displayName, systemImage: "desktopcomputer")
                    Label(store.currentDeviceID, systemImage: "number")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Section("Waiting On This Mac") {
                    ForEach(store.actionableTasksForCurrentDevice()) { task in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.prompt)
                                .lineLimit(2)
                            Text(task.status.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CompanionTheme.sidebarBackground(colorScheme))
            .navigationTitle("Codex Companion")
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    executorSettings
                    localRelayPanel
                    preflightPanel
                    controls
                    syncDiagnosticsPanel
                    historyImportPanel
                    taskTable
                }
                .padding(28)
                .frame(maxWidth: 980, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(CompanionTheme.screenBackground(colorScheme))
        }
        .task {
            helperService.refresh()
            refreshHelperRuntimeStatus()
            refreshPairedLocalControllerCount()
            writeBackgroundAgentConfiguration()
            startLocalRelayIfNeeded()
            let currentAgent = ensureAgent()
            if helperService.state == .enabled {
                currentAgent.stop()
            } else {
                currentAgent.start()
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    break
                }
                refreshHelperStatus()
            }
        }
        .confirmationDialog(
            pendingHelperAction?.title ?? "Helper",
            isPresented: helperConfirmationPresented,
            titleVisibility: .visible
        ) {
            if let pendingHelperAction {
                Button(pendingHelperAction.confirmButtonTitle, role: pendingHelperAction.role) {
                    perform(pendingHelperAction)
                }
            }
        } message: {
            if let pendingHelperAction {
                Text(pendingHelperAction.message)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "desktopcomputer.and.macbook")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 64, height: 64)
                .background(CompanionTheme.tintFill(.blue, colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                Text("CloudKit Mac Companion")
                    .font(.system(size: 34, weight: .black, design: .rounded))
                Text("Registers this Mac in your private CloudKit relay zone, polls queued tasks, and writes status events back for iPhone and iPad.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    CompanionPill(icon: "icloud", text: "Private CloudKit")
                    CompanionPill(icon: pollingPillIcon, text: pollingPillText)
                    CompanionPill(icon: "wrench.and.screwdriver", text: "Helper: \(helperService.statusText)")
                }
            }

            Spacer(minLength: 20)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CompanionTheme.heroGradient(colorScheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(CompanionTheme.hairline(colorScheme))
        }
    }

    private var executorSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Executor")
                    .font(.headline)

                Spacer()

                if isEditingExecutorSettings {
                    Button(action: resetExecutorDraftToDefaults) {
                        Label("Reset to Default", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)

                    Button(action: cancelExecutorSettingsEditing) {
                        Label("Cancel", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)

                    Button(action: saveExecutorSettings) {
                        Label("Save", systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasExecutorDraftChanges)
                } else {
                    Button(action: beginExecutorSettingsEditing) {
                        Label("Edit", systemImage: "pencil")
                    }
                    .buttonStyle(.bordered)
                }
            }

            Picker("Mode", selection: executorModeSelection) {
                ForEach(CodexExecutionMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!isEditingExecutorSettings)

            if displayedExecutorMode == .codexCLI {
                VStack(alignment: .leading, spacing: 10) {
                    if isEditingExecutorSettings {
                        TextField("Codex path", text: $draftCodexPath)
                            .textFieldStyle(.roundedBorder)
                        TextField("Workspace root", text: $draftWorkspaceRoot)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        ExecutorSettingValueRow(title: "Codex path", value: codexPath)
                        ExecutorSettingValueRow(title: "Workspace root", value: workspaceRoot)
                    }

                    Picker("Sandbox", selection: executorSandboxSelection) {
                        ForEach(CodexCLISandboxMode.allCases) { sandboxMode in
                            Text(sandboxMode.title).tag(sandboxMode.rawValue)
                        }
                    }
                    .disabled(!isEditingExecutorSettings)
                }
            } else {
                Text("Dry Run is safest for relay testing. It never launches shell commands or writes files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            helperStatus
        }
        .companionPanel()
    }

    private var helperStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Helper: \(helperService.statusText)", systemImage: "wrench.and.screwdriver")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Refresh") {
                    refreshHelperStatus()
                }
                .controlSize(.small)
            }

            HStack {
                Button("Register Helper") {
                    pendingHelperAction = .register
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Unregister") {
                    pendingHelperAction = .unregister
                }
                .controlSize(.small)
            }

            Text("Registration uses SMAppService.agent and may require approval in System Settings > General > Login Items. When enabled, the helper keeps polling CloudKit even if this window is idle.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let statusDetail = helperService.statusDetail {
                Text(statusDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let message = helperService.lastMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let backgroundAgentConfigMessage {
                Text(backgroundAgentConfigMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            helperRuntimeStatusView
        }
        .padding(12)
        .background(CompanionTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var localRelayPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Local Network Relay", systemImage: "bolt.horizontal.icloud.fill")
                        .font(.headline)
                    Text(localRelayDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Label(localServer.isRunning ? "Ready" : "Unavailable", systemImage: localServer.isRunning ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(localServer.isRunning ? .green : .orange)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(localServer.statusMessage ?? "Local relay has not started yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Restart") {
                    localServer.stop()
                    startLocalRelayIfNeeded()
                }
                .controlSize(.small)
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("One-time pairing code")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(localPairingCode)
                        .font(.system(size: 28, weight: .black, design: .monospaced))
                        .textSelection(.enabled)
                }

                Spacer()

                Button("New Code") {
                    localPairingCode = CodexLocalNetwork.makePairingCode()
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(CompanionTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            HStack(alignment: .center, spacing: 12) {
                Label("Paired controllers", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text("\(pairedLocalControllerCount)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(.primary)

                Spacer()

                Button("Forget All") {
                    CodexLocalPairedControllerStore.clearAll()
                    refreshPairedLocalControllerCount()
                    localPairingCode = CodexLocalNetwork.makePairingCode()
                }
                .controlSize(.small)
                .disabled(pairedLocalControllerCount == 0)
            }
            .padding(12)
            .background(CompanionTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let lastRequestSummary = localServer.lastRequestSummary {
                Text("Last local request: \(lastRequestSummary)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text("The code pairs a nearby iPhone or iPad once. After pairing, LAN requests must be signed by that device key. Codex CLI over LAN still requires explicit mobile approval for each task.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .companionPanel()
    }

    private func beginExecutorSettingsEditing() {
        draftExecutionModeRaw = executionModeRaw
        draftCodexPath = codexPath
        draftWorkspaceRoot = workspaceRoot
        draftSandboxModeRaw = sandboxModeRaw
        isEditingExecutorSettings = true
    }

    private func cancelExecutorSettingsEditing() {
        beginExecutorSettingsEditing()
        isEditingExecutorSettings = false
    }

    private func resetExecutorDraftToDefaults() {
        draftExecutionModeRaw = CodexExecutionMode.dryRun.rawValue
        draftCodexPath = CompanionExecutorConfiguration.defaultCodexPath
        draftWorkspaceRoot = CompanionExecutorConfiguration.defaultWorkspaceRoot
        draftSandboxModeRaw = CodexCLISandboxMode.readOnly.rawValue
    }

    private func saveExecutorSettings() {
        executionModeRaw = draftExecutionModeRaw
        codexPath = draftCodexPath.trimmingCharacters(in: .whitespacesAndNewlines)
        workspaceRoot = draftWorkspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        sandboxModeRaw = draftSandboxModeRaw
        isEditingExecutorSettings = false
        writeBackgroundAgentConfiguration()
        restartLocalRelay()
    }

    private func writeBackgroundAgentConfiguration() {
        let configuration = CodexBackgroundAgentConfiguration(
            schemaVersion: CodexHelperProtocol.schemaVersion,
            deviceID: store.currentDeviceID,
            deviceName: DeviceIdentity.displayName,
            executionMode: executionModeRaw,
            codexPath: codexPath,
            workspaceRoot: workspaceRoot,
            sandboxMode: sandboxModeRaw
        )

        do {
            try configuration.save()
            backgroundAgentConfigMessage = "Background agent config synced. Helper will poll CloudKit when registered."
        } catch {
            backgroundAgentConfigMessage = "Could not write background agent config: \(error.localizedDescription)"
        }
    }

    private var helperRuntimeStatusView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(helperRuntimeTitle, systemImage: helperRuntimeIcon)
                    .font(.caption.weight(.semibold))
                Spacer()
                if let helperRuntimeStatus {
                    Text(helperRuntimeStatus.updatedAt, style: .relative)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isHelperRuntimeStatusStale ? .orange : .secondary)
                }
            }

            Text(helperRuntimeMessage)
                .font(.caption)
                .foregroundStyle(isHelperRuntimeStatusStale ? .orange : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let activeTaskPrompt = helperRuntimeStatus?.activeTaskPrompt, !activeTaskPrompt.isEmpty {
                Text(activeTaskPrompt)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let nextPoll = helperRuntimeStatus?.nextCloudKitPollAllowedAt, Date() < nextPoll {
                Text("Next CloudKit poll: \(nextPoll.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var helperRuntimeTitle: String {
        if helperRuntimeStatusError != nil {
            return "Helper activity unavailable"
        }
        guard let helperRuntimeStatus else {
            return "No helper activity yet"
        }
        if isHelperRuntimeStatusStale {
            return "Helper activity stale"
        }
        return helperRuntimeStatus.state.capitalized
    }

    private var helperRuntimeIcon: String {
        guard helperRuntimeStatusError == nil else { return "exclamationmark.triangle" }
        guard let helperRuntimeStatus else { return "clock.badge.questionmark" }
        if isHelperRuntimeStatusStale { return "exclamationmark.clock" }
        switch helperRuntimeStatus.state {
        case "idle":
            return "checkmark.circle"
        case "polling", "handling":
            return "arrow.triangle.2.circlepath"
        case "backoff":
            return "hourglass"
        case "error":
            return "exclamationmark.triangle"
        default:
            return "clock"
        }
    }

    private var helperRuntimeMessage: String {
        if let helperRuntimeStatusError {
            return helperRuntimeStatusError
        }
        guard let helperRuntimeStatus else {
            return "The helper has not written a runtime status file yet."
        }
        if isHelperRuntimeStatusStale {
            return "\(helperRuntimeStatus.message) Last update is older than 2 minutes."
        }
        return helperRuntimeStatus.message
    }

    private var isHelperRuntimeStatusStale: Bool {
        guard let helperRuntimeStatus else { return false }
        return Date().timeIntervalSince(helperRuntimeStatus.updatedAt) > 120
    }

    private func refreshHelperRuntimeStatus() {
        do {
            helperRuntimeStatus = try CodexBackgroundAgentStatus.load()
            helperRuntimeStatusError = nil
        } catch CocoaError.fileReadNoSuchFile {
            helperRuntimeStatus = nil
            helperRuntimeStatusError = nil
        } catch {
            helperRuntimeStatusError = "Could not read helper activity: \(error.localizedDescription)"
        }
    }

    private func refreshPairedLocalControllerCount() {
        pairedLocalControllerCount = CodexLocalPairedControllerStore.pairedControllerCount
    }

    private var helperConfirmationPresented: Binding<Bool> {
        Binding {
            pendingHelperAction != nil
        } set: { isPresented in
            if !isPresented {
                pendingHelperAction = nil
            }
        }
    }

    private func ensureAgent() -> CompanionAgent {
        if let agent {
            return agent
        }

        let createdAgent = CompanionAgent(store: store) {
            executorConfiguration
        } shouldDeferCodexCLIExecution: {
            helperService.state == .enabled
        }
        agent = createdAgent
        return createdAgent
    }

    private func startLocalRelayIfNeeded() {
        localServer.start(
            deviceID: store.currentDeviceID,
            executionMode: executorConfiguration.executionMode,
            sandboxMode: executorConfiguration.sandboxMode,
            supportsLocalCLI: supportsLocalCodexCLIRelay,
            supportsHistorySync: true,
            supportsTranscriptSync: true
        ) { request, emit in
            try await runLocalNetworkTask(request, emit: emit)
        } cancelHandler: { request in
            try await cancelLocalNetworkTask(request)
        } historyHandler: { request in
            try await fetchLocalHistory(request)
        } transcriptHandler: { request in
            try await fetchLocalTranscript(request)
        }
    }

    private func restartLocalRelay() {
        localServer.stop()
        startLocalRelayIfNeeded()
    }

    private func refreshHelperStatus() {
        let previousState = helperService.state
        helperService.refresh()
        refreshHelperRuntimeStatus()
        stopForegroundPollingIfHelperIsEnabled()
        if previousState != helperService.state {
            restartLocalRelay()
        }
    }

    private func stopForegroundPollingIfHelperIsEnabled() {
        guard helperService.state == .enabled else { return }
        agent?.stop()
    }

    private func perform(_ action: HelperServiceAction) {
        let previousState = helperService.state
        switch action {
        case .register:
            helperService.register()
            stopForegroundPollingIfHelperIsEnabled()
        case .unregister:
            helperService.unregister()
            if helperService.state != .enabled {
                ensureAgent().start()
            }
        }
        if previousState != helperService.state {
            restartLocalRelay()
        }
        pendingHelperAction = nil
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button(foregroundPollingButtonTitle) {
                    if agent?.isRunning == true {
                        agent?.stop()
                    } else {
                        ensureAgent().start()
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("Sync Now") {
                    Task { await store.syncNow() }
                }

                if let lastTick = agent?.lastTick {
                    Text("Last tick: \(lastTick.formatted(date: .omitted, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(foregroundPollingDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .companionPanel()
    }

    private var foregroundPollingButtonTitle: String {
        if agent?.isRunning == true {
            return "Stop Foreground Polling"
        }
        if helperService.state == .enabled {
            return "Start Foreground Polling Anyway"
        }
        return "Start Foreground Polling"
    }

    private var foregroundPollingDetail: String {
        if agent?.isRunning == true, helperService.state == .enabled {
            return "Foreground polling is running while the background helper is also enabled. This is useful for debugging, but it creates duplicate CloudKit reads."
        }
        if agent?.isRunning == true {
            return "Foreground polling is handling CloudKit while this app is open."
        }
        if helperService.state == .enabled {
            return "Background helper is handling CloudKit polling. Foreground polling stays idle to avoid duplicate reads and extra rate limit pressure."
        }
        return "Foreground polling is idle. Start it here when the background helper is unavailable."
    }

    private var pollingPillIcon: String {
        if agent?.isRunning == true {
            return helperService.state == .enabled ? "exclamationmark.arrow.triangle.2.circlepath" : "antenna.radiowaves.left.and.right"
        }
        if helperService.state == .enabled {
            return "wrench.and.screwdriver.fill"
        }
        return "pause.circle"
    }

    private var pollingPillText: String {
        if agent?.isRunning == true {
            return helperService.state == .enabled ? "Foreground + helper" : "Foreground polling"
        }
        if helperService.state == .enabled {
            return "Helper polling"
        }
        return "Foreground idle"
    }

    private var preflightPanel: some View {
        CompanionPreflightPanel(checks: preflightChecks) {
            refreshHelperStatus()
            writeBackgroundAgentConfiguration()
            startLocalRelayIfNeeded()
            Task { await store.syncNow(includeHistory: false) }
        }
    }

    private var cloudKitPreflightCheck: CompanionPreflightCheck {
        if store.backendMode == .simulatorDemo {
            return CompanionPreflightCheck(
                id: "cloudkit",
                title: "CloudKit",
                detail: store.statusMessage ?? "Simulator demo backend is active.",
                state: .warning
            )
        }

        if let errorMessage = store.lastErrorMessage {
            return CompanionPreflightCheck(id: "cloudkit", title: "CloudKit", detail: errorMessage, state: .failure)
        }

        guard let report = store.lastSyncReport else {
            return CompanionPreflightCheck(id: "cloudkit", title: "CloudKit", detail: "No sync report yet.", state: .warning)
        }

        switch report.outcome {
        case .success:
            return CompanionPreflightCheck(
                id: "cloudkit",
                title: "CloudKit",
                detail: "Last sync at \(report.completedAt.formatted(date: .omitted, time: .standard)).",
                state: .success
            )
        case .failure(let message):
            return CompanionPreflightCheck(id: "cloudkit", title: "CloudKit", detail: message, state: .failure)
        }
    }

    private var pollingPreflightCheck: CompanionPreflightCheck {
        if agent?.isRunning == true {
            if helperService.state == .enabled {
                return CompanionPreflightCheck(id: "polling", title: "Foreground polling", detail: "Active while background helper is enabled; use this only for debugging.", state: .warning)
            }
            return CompanionPreflightCheck(id: "polling", title: "Foreground polling", detail: "Active.", state: .success)
        }
        if helperService.state == .enabled {
            return CompanionPreflightCheck(id: "polling", title: "Foreground polling", detail: "Idle; background helper is enabled.", state: .success)
        }
        return CompanionPreflightCheck(id: "polling", title: "Foreground polling", detail: "Idle.", state: .warning)
    }

    private var localNetworkPreflightCheck: CompanionPreflightCheck {
        if localServer.isRunning {
            let detail: String
            if executorConfiguration.executionMode == .codexCLI, !supportsLocalCodexCLIRelay {
                detail = "Advertising Bonjour service \(CodexLocalNetwork.serviceType); local Codex CLI is hidden until the helper is enabled."
            } else {
                detail = localServer.statusMessage ?? "Advertising Bonjour service \(CodexLocalNetwork.serviceType); signed pairing enabled."
            }
            return CompanionPreflightCheck(
                id: "local-network",
                title: "Local relay",
                detail: detail,
                state: .success
            )
        }
        return CompanionPreflightCheck(
            id: "local-network",
            title: "Local relay",
            detail: localServer.statusMessage ?? "Not advertising on the local network.",
            state: .warning
        )
    }

    private var helperPreflightCheck: CompanionPreflightCheck {
        switch helperService.state {
        case .enabled:
            return CompanionPreflightCheck(id: "helper", title: "Background helper", detail: "Enabled.", state: .success)
        case .requiresApproval:
            return CompanionPreflightCheck(id: "helper", title: "Background helper", detail: helperService.statusDetail ?? helperService.statusText, state: .warning)
        case .bundledNeedsRegister, .notRegistered:
            let state: CompanionPreflightState = executorConfiguration.executionMode == .codexCLI ? .failure : .warning
            return CompanionPreflightCheck(id: "helper", title: "Background helper", detail: helperService.statusDetail ?? helperService.statusText, state: state)
        case .notFound, .unknown:
            return CompanionPreflightCheck(id: "helper", title: "Background helper", detail: helperService.statusDetail ?? helperService.statusText, state: .failure)
        }
    }

    private var backgroundConfigurationPreflightCheck: CompanionPreflightCheck {
        guard let backgroundAgentConfigMessage else {
            return CompanionPreflightCheck(id: "background-config", title: "Background settings", detail: "No settings file status yet.", state: .warning)
        }

        let state: CompanionPreflightState = backgroundAgentConfigMessage.hasPrefix("Could not") ? .failure : .success
        return CompanionPreflightCheck(id: "background-config", title: "Background settings", detail: backgroundAgentConfigMessage, state: state)
    }

    private var executorPreflightChecks: [CompanionPreflightCheck] {
        guard executorConfiguration.executionMode == .codexCLI else {
            return [
                CompanionPreflightCheck(id: "executor", title: "Executor", detail: "Dry Run selected.", state: .success)
            ]
        }

        return [
            CompanionPreflightCheck(id: "executor", title: "Executor", detail: "Codex CLI selected.", state: .success),
            codexBinaryPreflightCheck,
            workspacePreflightCheck,
            sandboxPreflightCheck
        ]
    }

    private var codexBinaryPreflightCheck: CompanionPreflightCheck {
        let path = executorConfiguration.normalizedCodexPath
        guard !path.isEmpty else {
            return CompanionPreflightCheck(id: "codex-binary", title: "Codex binary", detail: "Path is empty.", state: .failure)
        }

        guard CodexHelperProtocol.allowedCodexPaths.contains(path) else {
            return CompanionPreflightCheck(id: "codex-binary", title: "Codex binary", detail: "Not in helper allowlist: \(path)", state: .failure)
        }

        guard FileManager.default.isExecutableFile(atPath: path) else {
            return CompanionPreflightCheck(id: "codex-binary", title: "Codex binary", detail: "Not executable: \(path)", state: .failure)
        }

        return CompanionPreflightCheck(id: "codex-binary", title: "Codex binary", detail: path, state: .success)
    }

    private var workspacePreflightCheck: CompanionPreflightCheck {
        let path = executorConfiguration.normalizedWorkspaceRoot
        guard !path.isEmpty else {
            return CompanionPreflightCheck(id: "workspace", title: "Workspace", detail: "Path is empty.", state: .failure)
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return CompanionPreflightCheck(id: "workspace", title: "Workspace", detail: "Folder not found: \(path)", state: .failure)
        }

        return CompanionPreflightCheck(id: "workspace", title: "Workspace", detail: path, state: .success)
    }

    private var sandboxPreflightCheck: CompanionPreflightCheck {
        switch executorConfiguration.sandboxMode {
        case .readOnly:
            return CompanionPreflightCheck(id: "sandbox", title: "Sandbox", detail: executorConfiguration.sandboxMode.title, state: .success)
        case .workspaceWrite:
            return CompanionPreflightCheck(id: "sandbox", title: "Sandbox", detail: "Workspace write access.", state: .warning)
        }
    }

    private var syncDiagnosticsPanel: some View {
        CompanionSyncDiagnosticsPanel(
            report: store.lastSyncReport,
            statusMessage: store.statusMessage,
            errorMessage: store.lastErrorMessage,
            isSyncing: store.isSyncing
        ) {
            Task { await store.syncNow(includeHistory: true) }
        }
    }

    private var historyImportPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Mac Codex History", systemImage: "clock.arrow.circlepath")
                        .font(.headline)
                    Text("Imports recent readable Codex transcripts into your private CloudKit zone so iPhone and iPad history is useful immediately. Metadata-only import is available when you want a lightweight index.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 8) {
                    Button {
                        importRecentFullTranscripts()
                    } label: {
                        Label("Import Recent Full Text", systemImage: "text.bubble.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isHistoryImportDisabled)

                    Button {
                        importCodexHistory()
                    } label: {
                        Label("Metadata Only", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isHistoryImportDisabled)
                }
            }

            switch historyImportState {
            case .idle:
                Text("Imported sessions appear in the iOS app after a manual sync.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .scanning:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning ~/.codex metadata...")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .syncing(let completed, let total):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Syncing \(completed) / \(total) sessions to CloudKit...")
                    }
                    ProgressView(value: total == 0 ? 0 : Double(completed), total: Double(max(total, 1)))
                        .frame(maxWidth: 260)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .success(let count):
                Label("Synced \(count) Codex history sessions.", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            case .failure(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()
                .padding(.vertical, 2)

            transcriptImportControls
        }
        .companionPanel()
    }

    private func importCodexHistory() {
        historyImportState = .scanning
        let sourceDeviceID = store.currentDeviceID
        Task {
            do {
                let sessions = try await Task.detached(priority: .userInitiated) {
                    try CodexHistoryImporter().loadSessions(sourceDeviceID: sourceDeviceID)
                }.value
                historyImportState = .syncing(completed: 0, total: sessions.count)
                try await store.upsertHistorySessions(sessions) { completed, total in
                    historyImportState = .syncing(completed: completed, total: total)
                }
                if selectedTranscriptSessionID == nil {
                    selectedTranscriptSessionID = sessions.first?.id ?? store.historySessions.first?.id
                }
                historyImportState = .success(sessions.count)
            } catch {
                historyImportState = .failure(error.localizedDescription)
            }
        }
    }


    private var transcriptImportControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Full Transcript", systemImage: "text.bubble")
                .font(.subheadline.weight(.semibold))

            Text("Full transcript import copies readable user/Codex/tool messages to private CloudKit. Pick one session or bulk import a recent range.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if store.historySessions.isEmpty {
                Text("Bulk import can scan ~/.codex, sync metadata, then upload readable transcripts for the selected time range.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Picker("Session", selection: transcriptSessionSelection) {
                        ForEach(Array(store.historySessions.prefix(80))) { session in
                            Text("\(session.title) - \(session.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .tag(Optional(session.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 460)

                    Button {
                        importFullTranscript()
                    } label: {
                        Label("Import Selected", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .disabled(transcriptImportState.isImporting || historyImportState.isImporting || selectedTranscriptSession == nil)
                }
            }

            Picker("Bulk Range", selection: $transcriptImportScopeRaw) {
                ForEach(TranscriptImportScope.allCases) { scope in
                    Text(scope.title).tag(scope.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)

            Button {
                importAllFullTranscripts()
            } label: {
                Label(transcriptImportScope.buttonTitle, systemImage: "tray.and.arrow.down.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(transcriptImportState.isImporting || historyImportState.isImporting)

            if transcriptImportState.isImporting {
                Button(role: .cancel) {
                    cancelTranscriptImport()
                } label: {
                    Label("Cancel Transcript Import", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
            }

            switch transcriptImportState {
            case .idle:
                Text("The primary history button imports recent 30 days of full text. Selected import ignores the range; bulk import uses \(transcriptImportScope.title).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .cancelling:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Cancelling transcript import...")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .preparingAll:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning ~/.codex and syncing metadata for \(transcriptImportScope.title.lowercased())...")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .reading(let title):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading transcript for \(title)...")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .readingAll(let current, let total, let title):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading \(current) / \(total): \(title)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .syncing(let chunks):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Syncing \(chunks) transcript chunks to CloudKit...")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .syncingAll(let current, let total, let chunks):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Syncing transcript \(current) / \(total) (\(chunks) chunks)...")
                    }
                    ProgressView(value: Double(current), total: Double(max(total, 1)))
                        .frame(maxWidth: 260)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .success(let items, let chunks):
                Label("Synced \(items) transcript items in \(chunks) chunks.", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            case .successAll(let imported, let items, let chunks, let skippedAlreadySynced, let failed):
                Label("Imported \(imported), skipped already synced \(skippedAlreadySynced), failed \(failed). \(items) items in \(chunks) chunks.", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(failed == 0 ? .green : .orange)
            case .cancelled(let imported, let skippedAlreadySynced, let failed):
                Label("Cancelled. Imported \(imported), skipped already synced \(skippedAlreadySynced), failed \(failed).", systemImage: "xmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            case .failure(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !failedTranscriptImports.isEmpty {
                failedTranscriptImportPanel
            }
        }
    }

    private var failedTranscriptImportPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Failed Imports", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
                Spacer()
                Button {
                    retryFailedTranscriptImports()
                } label: {
                    Label("Retry Failed", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(transcriptImportState.isImporting)
            }

            ForEach(Array(failedTranscriptImports.prefix(5))) { failure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(failure.session.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(failure.message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            if failedTranscriptImports.count > 5 {
                Text("+ \(failedTranscriptImports.count - 5) more failed imports")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(CompanionTheme.tintFill(.orange, colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func importFullTranscript() {
        guard let session = selectedTranscriptSession else {
            transcriptImportState = .failure("Import metadata first, then choose a session.")
            return
        }

        failedTranscriptImports = []
        selectedTranscriptSessionID = session.id
        transcriptImportState = .reading(session.title)
        let sourceDeviceID = store.currentDeviceID

        transcriptImportTask?.cancel()
        transcriptImportTask = Task {
            defer { transcriptImportTask = nil }
            do {
                try Task.checkCancellation()
                let chunks = try await Task.detached(priority: .userInitiated) {
                    try CodexHistoryImporter().loadTranscriptChunks(for: session, sourceDeviceID: sourceDeviceID)
                }.value
                try Task.checkCancellation()
                let itemCount = chunks.reduce(0) { $0 + $1.itemCount }
                transcriptImportState = .syncing(chunks: chunks.count)
                try await store.replaceHistoryTranscriptChunks(sessionID: session.id, chunks: chunks)
                try Task.checkCancellation()
                transcriptImportState = .success(items: itemCount, chunks: chunks.count)
            } catch is CancellationError {
                transcriptImportState = .cancelled(imported: 0, skippedAlreadySynced: 0, failed: 0)
            } catch {
                failedTranscriptImports = [TranscriptImportFailure(session: session, message: error.localizedDescription)]
                transcriptImportState = .failure(error.localizedDescription)
            }
        }
    }

    private func importAllFullTranscripts() {
        importFullTranscripts(scope: transcriptImportScope)
    }

    private func importRecentFullTranscripts() {
        importFullTranscripts(scope: .recent30Days)
    }

    private func importFullTranscripts(scope: TranscriptImportScope) {
        failedTranscriptImports = []
        transcriptImportState = .preparingAll
        let sourceDeviceID = store.currentDeviceID
        transcriptImportScopeRaw = scope.rawValue

        transcriptImportTask?.cancel()
        transcriptImportTask = Task {
            defer { transcriptImportTask = nil }
            var importedSessions = 0
            var skippedAlreadySyncedSessions = 0
            var failedSessions = 0
            do {
                try Task.checkCancellation()
                let allSessions = try await Task.detached(priority: .userInitiated) {
                    try CodexHistoryImporter().loadSessions(sourceDeviceID: sourceDeviceID)
                }.value
                let scopedSessions = scope.filter(allSessions, referenceDate: Date())
                try Task.checkCancellation()

                guard !scopedSessions.isEmpty else {
                    transcriptImportState = .failure("No local Codex sessions matched \(scope.title.lowercased()).")
                    return
                }

                historyImportState = .syncing(completed: 0, total: scopedSessions.count)
                try await store.upsertHistorySessions(scopedSessions) { completed, total in
                    historyImportState = .syncing(completed: completed, total: total)
                }
                try Task.checkCancellation()
                historyImportState = .success(scopedSessions.count)
                selectedTranscriptSessionID = selectedTranscriptSessionID ?? scopedSessions.first?.id

                let scopedSessionIDs = Set(scopedSessions.map(\.id))
                let scopedSessionOrder = Dictionary(uniqueKeysWithValues: scopedSessions.enumerated().map { ($0.element.id, $0.offset) })
                let refreshedSessions = store.historySessions
                    .filter { scopedSessionIDs.contains($0.id) }
                    .sorted { first, second in
                        (scopedSessionOrder[first.id] ?? Int.max) < (scopedSessionOrder[second.id] ?? Int.max)
                    }
                let sessionsToImport = refreshedSessions.filter { !isFullTranscriptCurrent(for: $0) }
                skippedAlreadySyncedSessions = refreshedSessions.count - sessionsToImport.count

                var totalItems = 0
                var totalChunks = 0
                var lastErrorMessage: String?

                for (offset, session) in sessionsToImport.enumerated() {
                    try Task.checkCancellation()
                    let current = offset + 1
                    transcriptImportState = .readingAll(current: current, total: sessionsToImport.count, title: session.title)

                    do {
                        let chunks = try await Task.detached(priority: .userInitiated) {
                            try CodexHistoryImporter().loadTranscriptChunks(for: session, sourceDeviceID: sourceDeviceID)
                        }.value
                        let itemCount = chunks.reduce(0) { $0 + $1.itemCount }
                        transcriptImportState = .syncingAll(current: current, total: sessionsToImport.count, chunks: chunks.count)
                        try Task.checkCancellation()
                        try await store.replaceHistoryTranscriptChunks(sessionID: session.id, chunks: chunks)
                        try Task.checkCancellation()
                        importedSessions += 1
                        totalItems += itemCount
                        totalChunks += chunks.count
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failedSessions += 1
                        lastErrorMessage = error.localizedDescription
                        failedTranscriptImports.append(TranscriptImportFailure(session: session, message: error.localizedDescription))
                    }
                }

                if importedSessions == 0, let lastErrorMessage {
                    transcriptImportState = .failure(lastErrorMessage)
                } else {
                    transcriptImportState = .successAll(
                        imported: importedSessions,
                        items: totalItems,
                        chunks: totalChunks,
                        skippedAlreadySynced: skippedAlreadySyncedSessions,
                        failed: failedSessions
                    )
                }
            } catch is CancellationError {
                transcriptImportState = .cancelled(
                    imported: importedSessions,
                    skippedAlreadySynced: skippedAlreadySyncedSessions,
                    failed: failedSessions
                )
            } catch {
                transcriptImportState = .failure(error.localizedDescription)
            }
        }
    }

    private func retryFailedTranscriptImports() {
        let sessionsToRetry = failedTranscriptImports.map(\.session)
        guard !sessionsToRetry.isEmpty else { return }

        failedTranscriptImports = []
        transcriptImportState = .preparingAll
        let sourceDeviceID = store.currentDeviceID

        transcriptImportTask?.cancel()
        transcriptImportTask = Task {
            defer { transcriptImportTask = nil }
            var importedSessions = 0
            var failedSessions = 0
            var totalItems = 0
            var totalChunks = 0
            var lastErrorMessage: String?

            do {
                for (offset, session) in sessionsToRetry.enumerated() {
                    try Task.checkCancellation()
                    let current = offset + 1
                    transcriptImportState = .readingAll(current: current, total: sessionsToRetry.count, title: session.title)

                    do {
                        let chunks = try await Task.detached(priority: .userInitiated) {
                            try CodexHistoryImporter().loadTranscriptChunks(for: session, sourceDeviceID: sourceDeviceID)
                        }.value
                        let itemCount = chunks.reduce(0) { $0 + $1.itemCount }
                        transcriptImportState = .syncingAll(current: current, total: sessionsToRetry.count, chunks: chunks.count)
                        try Task.checkCancellation()
                        try await store.replaceHistoryTranscriptChunks(sessionID: session.id, chunks: chunks)
                        try Task.checkCancellation()
                        importedSessions += 1
                        totalItems += itemCount
                        totalChunks += chunks.count
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failedSessions += 1
                        lastErrorMessage = error.localizedDescription
                        failedTranscriptImports.append(TranscriptImportFailure(session: session, message: error.localizedDescription))
                    }
                }

                if importedSessions == 0, let lastErrorMessage {
                    transcriptImportState = .failure(lastErrorMessage)
                } else {
                    transcriptImportState = .successAll(
                        imported: importedSessions,
                        items: totalItems,
                        chunks: totalChunks,
                        skippedAlreadySynced: 0,
                        failed: failedSessions
                    )
                }
            } catch is CancellationError {
                transcriptImportState = .cancelled(
                    imported: importedSessions,
                    skippedAlreadySynced: 0,
                    failed: failedSessions
                )
            } catch {
                transcriptImportState = .failure(error.localizedDescription)
            }
        }
    }

    private func cancelTranscriptImport() {
        transcriptImportState = .cancelling
        transcriptImportTask?.cancel()
    }

    private func isFullTranscriptCurrent(for session: CodexHistorySession) -> Bool {
        guard session.hasImportedFullTranscript,
              let fullTranscriptSyncedAt = session.fullTranscriptSyncedAt else {
            return false
        }
        return fullTranscriptSyncedAt >= session.updatedAt
    }

    private var taskTable: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent Tasks")
                    .font(.headline)
                Spacer()
                if !runningTasks.isEmpty {
                    Label("\(runningTasks.count) running", systemImage: "timer")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                }
            }

            if !runningTasks.isEmpty {
                CompanionRunningTasksView(tasks: runningTasks) { task in
                    latestActivity(for: task)?.message
                }
            }

            Table(store.tasks, selection: $selectedTaskID) {
                TableColumn("Workspace") { task in
                    Text(task.workspaceAlias)
                }
                TableColumn("Status") { task in
                    HStack(spacing: 6) {
                        if task.status == .running {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(task.status.title)
                    }
                }
                TableColumn("Activity") { task in
                    if let activity = latestActivity(for: task) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(activity.message)
                                .lineLimit(1)
                            Text(activity.createdAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No activity yet")
                            .foregroundStyle(.secondary)
                    }
                }
                TableColumn("Prompt") { task in
                    Text(task.prompt).lineLimit(1)
                }
            }
            .frame(minHeight: 160)

            if let focusedTask {
                CompanionTaskActivityView(
                    task: focusedTask,
                    events: store.events(for: focusedTask.id)
                )
            }
        }
        .companionPanel()
    }

    private func latestActivity(for task: CodexTask) -> TaskActivityDisplay? {
        TaskActivityDisplay.latest(task: task, events: store.events(for: task.id))
    }

    private func runLocalNetworkTask(
        _ request: CodexLocalTaskRequest,
        emit: @escaping @MainActor (CodexLocalTaskSnapshot) async -> Void
    ) async throws {
        let didPairController = try validateLocalPairing(for: request)

        let now = Date()
        let configuration = executorConfiguration
        var task = CodexTask(
            id: request.requestID,
            targetDeviceID: store.currentDeviceID,
            workspaceAlias: request.workspaceAlias.isEmpty ? "default" : request.workspaceAlias,
            prompt: request.prompt,
            status: .queued,
            createdAt: now,
            updatedAt: now
        )
        var events: [CodexTaskEvent] = []
        var approval: CodexApproval?
        let cancellationFlag = CodexTaskCancellationFlag()
        localCancellationFlags[task.id] = cancellationFlag
        localTaskSourceDeviceIDs[task.id] = request.sourceDeviceID
        defer {
            localCancellationFlags[task.id] = nil
        }

        func appendEvent(kind: TaskEventKind, message: String) {
            events.append(
                CodexTaskEvent(
                    id: UUID().uuidString,
                    taskID: task.id,
                    sequence: events.count + 1,
                    kind: kind,
                    message: message,
                    createdAt: Date()
                )
            )
        }

        func publish(isFinal: Bool, summary: String) async {
            let snapshot = CodexLocalTaskSnapshot(
                schemaVersion: CodexLocalNetwork.schemaVersion,
                requestID: request.requestID,
                companionDevice: store.currentDevice,
                task: task,
                events: events,
                approval: approval,
                isFinal: isFinal,
                summary: summary
            )
            cacheLocalSnapshot(snapshot)
            store.applyLocalNetworkSnapshot(snapshot)
            await emit(snapshot)
            Task {
                await store.mirrorLocalNetworkSnapshotToCloud(snapshot)
            }
        }

        switch configuration.executionMode {
        case .dryRun:
            appendEvent(
                kind: .status,
                message: didPairController ? "Controller key paired and task accepted over local network." : "Task accepted over signed local network."
            )
            await publish(isFinal: false, summary: "Queued over LAN")

            try await Task.sleep(for: .milliseconds(250))
            task.status = .running
            task.updatedAt = Date()
            appendEvent(kind: .status, message: "Status changed to Running.")
            await publish(isFinal: false, summary: "Running dry-run locally")

            do {
                let executor = DryRunCodexExecutor()
                try await executor.run(task: task, shouldCancel: { cancellationFlag.isCancelled }) { message in
                    appendEvent(kind: .log, message: message)
                    await publish(isFinal: false, summary: message)
                }

                task.status = .done
                task.updatedAt = Date()
                appendEvent(kind: .status, message: "Status changed to Done.")
                await publish(isFinal: true, summary: "Done")
            } catch {
                if cancellationFlag.isCancelled {
                    if latestLocalSnapshots[task.id]?.task.status != .cancelled {
                        task.status = .cancelled
                        task.updatedAt = Date()
                        appendEvent(kind: .status, message: "Status changed to Cancelled.")
                        await publish(isFinal: true, summary: "Cancelled")
                    }
                    return
                }
                throw error
            }
        case .codexCLI:
            guard supportsLocalCodexCLIRelay else {
                throw CodexLocalNetworkError.remoteError("Local Codex CLI requires the Mac helper to be enabled.")
            }
            try configuration.validateForApproval()
            guard let localApproval = request.localApproval,
                  localApproval.status == .approved,
                  localApproval.executionMode == .codexCLI else {
                throw CodexLocalNetworkError.remoteError("Local Codex CLI requires explicit mobile approval for this signed LAN request.")
            }
            guard localApproval.sandboxMode == configuration.sandboxMode else {
                throw CodexLocalNetworkError.remoteError("Local Codex CLI approval no longer matches the Mac sandbox setting. Review and send the task again.")
            }

            let command = "Run `codex exec` at \(configuration.normalizedCodexPath) in \(configuration.normalizedWorkspaceRoot) using \(configuration.sandboxMode.title) sandbox."
            approval = CodexApproval(
                id: "approval-\(request.requestID)",
                taskID: task.id,
                command: command,
                riskLevel: configuration.sandboxMode == .readOnly ? "medium" : "high",
                status: .approved,
                executionMode: .codexCLI,
                codexPath: configuration.normalizedCodexPath,
                workspaceRoot: configuration.normalizedWorkspaceRoot,
                sandboxMode: configuration.sandboxMode,
                createdAt: localApproval.approvedAt,
                updatedAt: Date()
            )
            appendEvent(
                kind: .approvalRequest,
                message: "Mobile controller approved local Codex CLI before executor access: \(command)"
            )
            appendEvent(
                kind: .status,
                message: didPairController ? "Controller key paired and local Codex CLI task accepted." : "Local Codex CLI task accepted over signed LAN."
            )
            task.status = .running
            task.updatedAt = Date()
            appendEvent(kind: .status, message: "Status changed to Running.")
            await publish(isFinal: false, summary: "Running Codex CLI over LAN")

            do {
                let executor = CodexCLIExecutor()
                try await executor.run(task: task, configuration: configuration) { message in
                    appendEvent(kind: .log, message: message)
                    await publish(isFinal: false, summary: message)
                }

                task.status = .done
                task.updatedAt = Date()
                appendEvent(kind: .status, message: "Status changed to Done.")
                await publish(isFinal: true, summary: "Done")
            } catch {
                task.status = .failed
                task.updatedAt = Date()
                appendEvent(kind: .error, message: error.localizedDescription)
                if cancellationFlag.isCancelled {
                    if latestLocalSnapshots[task.id]?.task.status != .cancelled {
                        task.status = .cancelled
                        task.updatedAt = Date()
                        appendEvent(kind: .status, message: "Status changed to Cancelled.")
                        await publish(isFinal: true, summary: "Cancelled")
                    }
                } else {
                    await publish(isFinal: true, summary: "Failed")
                }
            }
        }
    }

    private func fetchLocalHistory(_ request: CodexLocalHistoryRequest) async throws -> CodexLocalHistoryResponse {
        _ = try validateLocalPairing(for: request)
        let sourceDeviceID = store.currentDeviceID
        let limit = min(max(request.limit, 1), 200)
        let sessions = try await Task.detached(priority: .userInitiated) {
            try CodexHistoryImporter().loadSessions(sourceDeviceID: sourceDeviceID)
        }.value

        return CodexLocalHistoryResponse(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            requestID: request.requestID,
            companionDevice: store.currentDevice,
            sessions: Array(sessions.prefix(limit)),
            generatedAt: Date()
        )
    }

    private func fetchLocalTranscript(_ request: CodexLocalTranscriptRequest) async throws -> CodexLocalTranscriptResponse {
        _ = try validateLocalPairing(for: request)
        let sourceDeviceID = store.currentDeviceID
        let sessions = try await Task.detached(priority: .userInitiated) {
            try CodexHistoryImporter().loadSessions(sourceDeviceID: sourceDeviceID)
        }.value
        guard var session = sessions.first(where: { $0.id == request.sessionID || $0.codexSessionID == request.codexSessionID }) else {
            throw CodexLocalNetworkError.remoteError("Local Codex history session was not found on this Mac.")
        }
        session.id = request.sessionID

        let sessionForTranscript = session
        let chunks = try await Task.detached(priority: .userInitiated) {
            try CodexHistoryImporter().loadTranscriptChunks(for: sessionForTranscript, sourceDeviceID: sourceDeviceID)
        }.value

        let syncedAt = chunks.map(\.syncedAt).max() ?? Date()
        session.fullTranscriptItemCount = chunks.reduce(0) { $0 + $1.itemCount }
        session.fullTranscriptChunkCount = chunks.count
        session.fullTranscriptSyncedAt = syncedAt
        session.syncedAt = max(session.syncedAt, syncedAt)

        return CodexLocalTranscriptResponse(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            requestID: request.requestID,
            companionDevice: store.currentDevice,
            session: session,
            chunks: chunks,
            generatedAt: Date()
        )
    }

    private struct LocalPairingValidationInput {
        let sourceDeviceID: String
        let pairingCode: String
        let publicKey: String?
        let hasValidPairingProof: Bool
        let invalidSignatureMessage: String
    }

    private func validateLocalPairing(for request: CodexLocalTaskRequest) throws -> Bool {
        try validateLocalPairing(
            LocalPairingValidationInput(
                sourceDeviceID: request.sourceDeviceID,
                pairingCode: request.pairingCode,
                publicKey: request.pairingProof?.publicKey,
                hasValidPairingProof: request.hasValidPairingProof(),
                invalidSignatureMessage: "Local request signature could not be verified. Reset pairing on the controller and enter the current Mac pairing code."
            )
        )
    }

    private func validateLocalPairing(for request: CodexLocalHistoryRequest) throws -> Bool {
        try validateLocalPairing(
            LocalPairingValidationInput(
                sourceDeviceID: request.sourceDeviceID,
                pairingCode: request.pairingCode,
                publicKey: request.pairingProof?.publicKey,
                hasValidPairingProof: request.hasValidPairingProof(),
                invalidSignatureMessage: "Local history request signature could not be verified. Reset pairing on the controller and enter the current Mac pairing code."
            )
        )
    }

    private func validateLocalPairing(for request: CodexLocalTranscriptRequest) throws -> Bool {
        try validateLocalPairing(
            LocalPairingValidationInput(
                sourceDeviceID: request.sourceDeviceID,
                pairingCode: request.pairingCode,
                publicKey: request.pairingProof?.publicKey,
                hasValidPairingProof: request.hasValidPairingProof(),
                invalidSignatureMessage: "Local transcript request signature could not be verified. Reset pairing on the controller and enter the current Mac pairing code."
            )
        )
    }

    private func validateLocalPairing(_ input: LocalPairingValidationInput) throws -> Bool {
        guard input.hasValidPairingProof, let publicKey = input.publicKey else {
            throw CodexLocalNetworkError.remoteError(input.invalidSignatureMessage)
        }

        let storedPublicKey = CodexLocalPairedControllerStore.publicKey(for: input.sourceDeviceID)
        let normalizedPairingCode = CodexLocalNetwork.normalizedPairingCode(input.pairingCode)
        let hasCurrentPairingCode = normalizedPairingCode.count == CodexLocalNetwork.pairingCodeLength
            && normalizedPairingCode == localPairingCode

        if let storedPublicKey {
            guard storedPublicKey == publicKey else {
                guard hasCurrentPairingCode else {
                    throw CodexLocalNetworkError.remoteError("Local device key changed. Enter the current Mac pairing code to pair again.")
                }
                registerLocalPairingPublicKey(publicKey, sourceDeviceID: input.sourceDeviceID)
                return true
            }
            return false
        }

        guard hasCurrentPairingCode else {
            throw CodexLocalNetworkError.remoteError("Local pairing code did not match. Enter the current code shown on the Mac companion.")
        }

        registerLocalPairingPublicKey(publicKey, sourceDeviceID: input.sourceDeviceID)
        return true
    }

    private func registerLocalPairingPublicKey(_ publicKey: String, sourceDeviceID: String) {
        CodexLocalPairedControllerStore.setPublicKey(publicKey, for: sourceDeviceID)
        refreshPairedLocalControllerCount()
        localPairingCode = CodexLocalNetwork.makePairingCode()
    }

    private func cancelLocalNetworkTask(_ request: CodexLocalCancelRequest) async throws -> CodexLocalTaskSnapshot {
        try validateLocalCancellation(for: request)

        guard localTaskSourceDeviceIDs[request.taskID] == request.sourceDeviceID else {
            throw CodexLocalNetworkError.remoteError("Only the controller that created this local task can cancel it over LAN.")
        }

        guard let cancellationFlag = localCancellationFlags[request.taskID] else {
            if let snapshot = latestLocalSnapshots[request.taskID] {
                return snapshot
            }
            throw CodexLocalNetworkError.remoteError("No active local task was found on this Mac.")
        }

        cancellationFlag.cancel()
        if executorConfiguration.executionMode == .codexCLI {
            _ = try? await CodexCLIExecutor().cancel(taskID: request.taskID)
        }

        guard let latestSnapshot = latestLocalSnapshots[request.taskID] else {
            throw CodexLocalNetworkError.remoteError("Local task has not published a snapshot yet.")
        }

        guard latestSnapshot.task.status == .queued
            || latestSnapshot.task.status == .needsApproval
            || latestSnapshot.task.status == .running else {
            return latestSnapshot
        }

        var task = latestSnapshot.task
        task.status = .cancelled
        task.updatedAt = Date()

        var events = latestSnapshot.events
        events.append(
            CodexTaskEvent(
                id: UUID().uuidString,
                taskID: task.id,
                sequence: ((events.map(\.sequence).max()) ?? 0) + 1,
                kind: .status,
                message: "Task cancelled over signed local network.",
                createdAt: Date()
            )
        )

        let snapshot = CodexLocalTaskSnapshot(
            schemaVersion: CodexLocalNetwork.schemaVersion,
            requestID: latestSnapshot.requestID,
            companionDevice: latestSnapshot.companionDevice,
            task: task,
            events: events,
            approval: latestSnapshot.approval,
            isFinal: true,
            summary: "Cancelled"
        )
        cacheLocalSnapshot(snapshot)
        store.applyLocalNetworkSnapshot(snapshot)
        Task {
            await store.mirrorLocalNetworkSnapshotToCloud(snapshot)
        }
        return snapshot
    }

    private func cacheLocalSnapshot(_ snapshot: CodexLocalTaskSnapshot) {
        latestLocalSnapshots[snapshot.task.id] = snapshot

        let cachedTaskIDs = latestLocalSnapshots.values
            .sorted { $0.task.updatedAt > $1.task.updatedAt }
            .map(\.task.id)
        for taskID in cachedTaskIDs.dropFirst(Self.localSnapshotCacheLimit) where localCancellationFlags[taskID] == nil {
            latestLocalSnapshots.removeValue(forKey: taskID)
            localTaskSourceDeviceIDs.removeValue(forKey: taskID)
        }
    }

    private func validateLocalCancellation(for request: CodexLocalCancelRequest) throws {
        guard request.hasValidPairingProof(), let pairingProof = request.pairingProof else {
            throw CodexLocalNetworkError.remoteError("Local cancellation signature could not be verified.")
        }

        guard let storedPublicKey = CodexLocalPairedControllerStore.publicKey(for: request.sourceDeviceID),
              storedPublicKey == pairingProof.publicKey else {
            throw CodexLocalNetworkError.remoteError("This controller is not paired for local cancellation.")
        }
    }
}

private struct ExecutorSettingValueRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "Default not set" : value)
                .font(.caption.monospaced())
                .foregroundStyle(value.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct TaskActivityDisplay: Identifiable {
    let id: String
    let kind: TaskEventKind
    let message: String
    let createdAt: Date
    let isSynthetic: Bool

    init(event: CodexTaskEvent) {
        id = event.id
        kind = event.kind
        message = event.message
        createdAt = event.createdAt
        isSynthetic = false
    }

    static func latest(task: CodexTask, events: [CodexTaskEvent]) -> TaskActivityDisplay? {
        let latestEvent = events.last
        if let fallback = statusFallback(for: task, latestEvent: latestEvent) {
            return fallback
        }
        return latestEvent.map(TaskActivityDisplay.init)
    }

    static func timeline(task: CodexTask, events: [CodexTaskEvent], limit: Int?) -> [TaskActivityDisplay] {
        let visibleEvents = limit.map { Array(events.suffix($0)) } ?? events
        let recentEvents = visibleEvents.reversed().map(TaskActivityDisplay.init)
        guard let fallback = statusFallback(for: task, latestEvent: events.last) else {
            return recentEvents
        }
        return [fallback] + recentEvents
    }

    private static func statusFallback(for task: CodexTask, latestEvent: CodexTaskEvent?) -> TaskActivityDisplay? {
        guard shouldShowStatusFallback(for: task, latestEvent: latestEvent) else { return nil }
        let kind: TaskEventKind = task.status == .failed ? .error : .status
        return TaskActivityDisplay(
            id: "status-\(task.id)-\(task.status.rawValue)-\(Int(task.updatedAt.timeIntervalSince1970))",
            kind: kind,
            message: fallbackMessage(for: task.status),
            createdAt: task.updatedAt,
            isSynthetic: true
        )
    }

    private init(
        id: String,
        kind: TaskEventKind,
        message: String,
        createdAt: Date,
        isSynthetic: Bool
    ) {
        self.id = id
        self.kind = kind
        self.message = message
        self.createdAt = createdAt
        self.isSynthetic = isSynthetic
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
            "Status changed to Running. Waiting for helper activity."
        case .needsApproval:
            "Status changed to Needs Approval."
        case .done:
            "Status changed to Done."
        case .failed:
            "Task failed, but the final error event was not synced."
        case .cancelled:
            "Status changed to Cancelled."
        }
    }
}

private struct CompanionRunningTasksView: View {
    let tasks: [CodexTask]
    let latestActivityMessage: (CodexTask) -> String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(tasks) { task in
                HStack(alignment: .top, spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.prompt)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(latestActivityMessage(task) ?? "Waiting for the Mac companion to write the first activity event.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Text(task.updatedAt, style: .relative)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

}

private struct CompanionTaskActivityView: View {
    private static let recentActivityLimit = 8
    let task: CodexTask
    let events: [CodexTaskEvent]
    @State private var isActivityExpanded = false
    @State private var showsAllActivity = false
    @State private var expandedActivityIDs: Set<TaskActivityDisplay.ID> = []

    private var latestActivity: TaskActivityDisplay? {
        TaskActivityDisplay.latest(task: task, events: events)
    }

    private var hasStaleRunningActivity: Bool {
        guard task.status == .running,
              let latestActivity else {
            return task.status == .running
        }
        return Date().timeIntervalSince(latestActivity.createdAt) > 60
    }

    private var visibleActivity: [TaskActivityDisplay] {
        TaskActivityDisplay.timeline(
            task: task,
            events: events,
            limit: showsAllActivity ? nil : Self.recentActivityLimit
        )
    }

    private var hiddenActivityCount: Int {
        max(0, events.count - Self.recentActivityLimit)
    }

    private var activityCountText: String {
        events.count == 1 ? "1 event" : "\(events.count) events"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if isActivityExpanded {
                expandedContent
            } else {
                collapsedSummary
            }
        }
        .animation(.default, value: isActivityExpanded)
        .onChange(of: task.id) {
            isActivityExpanded = false
            showsAllActivity = false
            expandedActivityIDs.removeAll()
        }
    }

    private var header: some View {
        Button(action: toggleActivitySection) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isActivityExpanded ? "chevron.down.circle.fill" : "chevron.right.circle.fill")
                    .imageScale(.medium)
                    .foregroundStyle(.secondary)

                Label("Task Activity", systemImage: "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))

                if !events.isEmpty {
                    Text(activityCountText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(task.id)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(isActivityExpanded ? "Collapse task activity" : "Expand task activity")
        .accessibilityLabel(isActivityExpanded ? "Collapse task activity" : "Expand task activity")
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 10) {

            HStack(spacing: 8) {
                CompanionPill(icon: "folder", text: task.workspaceAlias)
                CompanionPill(icon: task.status.activityIcon, text: task.status.title)
                CompanionPill(icon: "clock", text: "Updated \(task.updatedAt.formatted(date: .omitted, time: .shortened))")
            }

            if hasStaleRunningActivity {
                Label("Running with no new activity since the last event. Codex may still be executing without streaming output, or the helper may be waiting for codex exec to return.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if visibleActivity.isEmpty {
                Text("No activity has been written for this task yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                HStack(spacing: 10) {
                    Text(activityCountText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hiddenActivityCount > 0 {
                        Button(showsAllActivity ? "Show recent only" : "Show \(hiddenActivityCount) earlier events") {
                            showsAllActivity.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visibleActivity) { activity in
                        CompanionTaskActivityRow(
                            activity: activity,
                            isExpanded: expandedActivityIDs.contains(activity.id),
                            onToggleExpanded: { toggleActivityExpansion(activity.id) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var collapsedSummary: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: latestActivity?.kind.activityIcon ?? task.status.activityIcon)
                .foregroundStyle(latestActivity?.kind.activityTint ?? .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(latestActivity?.message ?? "No activity has been written for this task yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    Text(task.workspaceAlias)
                    Text(task.status.title)
                    Text("Updated \(task.updatedAt.formatted(date: .omitted, time: .shortened))")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: toggleActivitySection)
    }

    private func toggleActivitySection() {
        isActivityExpanded.toggle()
    }

    private func toggleActivityExpansion(_ activityID: TaskActivityDisplay.ID) {
        if expandedActivityIDs.contains(activityID) {
            expandedActivityIDs.remove(activityID)
        } else {
            expandedActivityIDs.insert(activityID)
        }
    }
}

private struct CompanionTaskActivityRow: View {
    let activity: TaskActivityDisplay
    let isExpanded: Bool
    let onToggleExpanded: () -> Void

    private var isCollapsible: Bool {
        activity.message.count > 180 || activity.message.contains("\n")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: activity.kind.activityIcon)
                .foregroundStyle(activity.kind.activityTint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 5) {
                Text(activity.message)
                    .font(.caption)
                    .lineLimit(isExpanded || !isCollapsible ? nil : 2)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    Text(activity.createdAt, style: .relative)
                    if activity.isSynthetic {
                        Text("from task status")
                    }
                    if isCollapsible {
                        Button {
                            onToggleExpanded()
                        } label: {
                            Label(isExpanded ? "Collapse output" : "Expand output", systemImage: isExpanded ? "chevron.up" : "chevron.down")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isCollapsible && !isExpanded {
                onToggleExpanded()
            }
        }
    }
}

private extension CodexTaskStatus {
    var activityIcon: String {
        switch self {
        case .queued: "clock"
        case .needsApproval: "hand.raised"
        case .running: "timer"
        case .done: "checkmark.circle"
        case .failed: "xmark.octagon"
        case .cancelled: "slash.circle"
        }
    }
}

private extension TaskEventKind {
    var activityIcon: String {
        switch self {
        case .status: "arrow.triangle.2.circlepath"
        case .log: "terminal"
        case .error: "exclamationmark.triangle"
        case .approvalRequest: "hand.raised"
        }
    }

    var activityTint: Color {
        switch self {
        case .status: .blue
        case .log: .secondary
        case .error: .red
        case .approvalRequest: .orange
        }
    }
}

private struct CompanionPill: View {
    let icon: String
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(CompanionTheme.pillBackground(colorScheme), in: Capsule())
    }
}

private struct CompanionPreflightPanel: View {
    let checks: [CompanionPreflightCheck]
    let refresh: () -> Void

    private var summaryState: CompanionPreflightState {
        if checks.contains(where: { $0.state == .failure }) {
            return .failure
        }
        if checks.contains(where: { $0.state == .warning }) {
            return .warning
        }
        return .success
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Label("Preflight", systemImage: summaryState.icon)
                    .font(.headline)
                    .foregroundStyle(summaryState.tint)

                Spacer()

                Button {
                    refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }

            VStack(spacing: 0) {
                ForEach(checks.indices, id: \.self) { index in
                    preflightRow(checks[index])
                    if index < checks.index(before: checks.endIndex) {
                        Divider()
                    }
                }
            }
        }
        .companionPanel()
    }

    private func preflightRow(_ check: CompanionPreflightCheck) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: check.state.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(check.state.tint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                    .font(.caption.weight(.semibold))
                Text(check.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)
        }
        .padding(.vertical, 8)
    }
}

private struct CompanionPreflightCheck: Identifiable, Equatable {
    var id: String
    var title: String
    var detail: String
    var state: CompanionPreflightState
}

private enum CompanionPreflightState: Equatable {
    case success
    case warning
    case failure

    var icon: String {
        switch self {
        case .success:
            "checkmark.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        case .failure:
            "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .success:
            .green
        case .warning:
            .orange
        case .failure:
            .red
        }
    }
}

private struct CompanionSyncDiagnosticsPanel: View {
    let report: CodexCloudSyncReport?
    let statusMessage: String?
    let errorMessage: String?
    let isSyncing: Bool
    let sync: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Label("CloudKit Diagnostics", systemImage: statusIcon)
                    .font(.headline)
                    .foregroundStyle(statusTint)

                Spacer()

                Button {
                    sync()
                } label: {
                    Label("Sync Now", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isSyncing)
            }

            Text(primaryMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                CompanionDiagnosticPill(icon: "desktopcomputer", text: "\(report?.deviceCount ?? 0) devices")
                CompanionDiagnosticPill(icon: "terminal", text: "\(report?.taskCount ?? 0) tasks")
                CompanionDiagnosticPill(icon: "clock.arrow.circlepath", text: "\(report?.historyCount ?? 0) history")
                CompanionDiagnosticPill(icon: "text.bubble", text: "\(report?.transcriptChunkCount ?? 0) chunks")
            }

            if let report {
                Text("Last \(report.operation.lowercased()) \(report.completedAt, style: .relative), \(report.includeHistory ? "included history" : "live records only").")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .companionPanel()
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
            return "No CloudKit sync report yet."
        }
        return "\(report.outcome.title) on \(report.backendMode.title)."
    }

    private var statusIcon: String {
        if isSyncing {
            return "arrow.triangle.2.circlepath"
        }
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

private struct CompanionDiagnosticPill: View {
    let icon: String
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(CompanionTheme.pillBackground(colorScheme), in: Capsule())
    }
}

private struct TranscriptImportFailure: Identifiable, Equatable {
    var session: CodexHistorySession
    var message: String

    var id: CodexHistorySession.ID { session.id }
}

private enum HistoryImportState: Equatable {
    case idle
    case scanning
    case syncing(completed: Int, total: Int)
    case success(Int)
    case failure(String)

    var isImporting: Bool {
        switch self {
        case .scanning, .syncing:
            true
        case .idle, .success, .failure:
            false
        }
    }
}

private enum TranscriptImportScope: String, CaseIterable, Identifiable {
    case recent7Days
    case recent30Days
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent7Days:
            "7 days"
        case .recent30Days:
            "30 days"
        case .all:
            "All"
        }
    }

    var buttonTitle: String {
        switch self {
        case .recent7Days:
            "Import Recent 7 Days"
        case .recent30Days:
            "Import Recent 30 Days"
        case .all:
            "Import All Full Transcripts"
        }
    }

    func filter(_ sessions: [CodexHistorySession], referenceDate: Date) -> [CodexHistorySession] {
        switch self {
        case .recent7Days:
            return sessions.filter { $0.updatedAt >= referenceDate.addingTimeInterval(-7 * 24 * 60 * 60) }
        case .recent30Days:
            return sessions.filter { $0.updatedAt >= referenceDate.addingTimeInterval(-30 * 24 * 60 * 60) }
        case .all:
            return sessions
        }
    }
}


private enum TranscriptImportState: Equatable {
    case idle
    case cancelling
    case preparingAll
    case reading(String)
    case readingAll(current: Int, total: Int, title: String)
    case syncing(chunks: Int)
    case syncingAll(current: Int, total: Int, chunks: Int)
    case success(items: Int, chunks: Int)
    case successAll(imported: Int, items: Int, chunks: Int, skippedAlreadySynced: Int, failed: Int)
    case cancelled(imported: Int, skippedAlreadySynced: Int, failed: Int)
    case failure(String)

    var isImporting: Bool {
        switch self {
        case .cancelling, .preparingAll, .reading, .readingAll, .syncing, .syncingAll:
            true
        case .idle, .success, .successAll, .cancelled, .failure:
            false
        }
    }
}

private enum HelperServiceAction {
    case register
    case unregister

    var title: String {
        switch self {
        case .register:
            "Register Helper?"
        case .unregister:
            "Unregister Helper?"
        }
    }

    var confirmButtonTitle: String {
        switch self {
        case .register:
            "Register Helper"
        case .unregister:
            "Unregister Helper"
        }
    }

    var message: String {
        switch self {
        case .register:
            "This adds a user-level LaunchAgent/Login Item so the Mac helper can poll CloudKit and run approved Codex requests in the background."
        case .unregister:
            "This removes the helper registration so Codex CLI tasks can no longer reach the local helper."
        }
    }

    var role: ButtonRole? {
        switch self {
        case .register:
            nil
        case .unregister:
            .destructive
        }
    }
}
