import SwiftUI

struct CompanionRootView: View {
    var store: CodexCloudStore
    @State private var agent: CompanionAgent?
    @State private var helperService = CodexHelperServiceController()
    @State private var pendingHelperAction: HelperServiceAction?
    @State private var historyImportState = HistoryImportState.idle
    @State private var backgroundAgentConfigMessage: String?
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
            .navigationTitle("Codex Companion")
        } detail: {
            VStack(alignment: .leading, spacing: 22) {
                header
                executorSettings
                controls
                historyImportPanel
                taskTable
                Spacer()
            }
            .padding(28)
        }
        .task {
            writeBackgroundAgentConfiguration()
            if agent == nil {
                let createdAgent = CompanionAgent(store: store) {
                    executorConfiguration
                }
                agent = createdAgent
                if helperService.statusText != "Enabled" {
                    createdAgent.start()
                }
            }
        }
        .onChange(of: executionModeRaw) { _, _ in writeBackgroundAgentConfiguration() }
        .onChange(of: codexPath) { _, _ in writeBackgroundAgentConfiguration() }
        .onChange(of: workspaceRoot) { _, _ in writeBackgroundAgentConfiguration() }
        .onChange(of: sandboxModeRaw) { _, _ in writeBackgroundAgentConfiguration() }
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
        VStack(alignment: .leading, spacing: 8) {
            Text("CloudKit Mac Companion")
                .font(.largeTitle.weight(.bold))
            Text("This app registers your Mac in the private CloudKit relay zone, polls queued tasks, and writes status events back for the iOS app.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private var executorSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Executor")
                .font(.headline)

            Picker("Mode", selection: $executionModeRaw) {
                ForEach(CodexExecutionMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)

            if executorConfiguration.executionMode == .codexCLI {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Codex path", text: $codexPath)
                        .textFieldStyle(.roundedBorder)
                    TextField("Workspace root", text: $workspaceRoot)
                        .textFieldStyle(.roundedBorder)
                    Picker("Sandbox", selection: $sandboxModeRaw) {
                        ForEach(CodexCLISandboxMode.allCases) { sandboxMode in
                            Text(sandboxMode.title).tag(sandboxMode.rawValue)
                        }
                    }
                }
            } else {
                Text("Dry Run is safest for relay testing. It never launches shell commands or writes files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            helperStatus
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var helperStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Helper: \(helperService.statusText)", systemImage: "wrench.and.screwdriver")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Refresh") {
                    helperService.refresh()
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
        }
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

    private var helperConfirmationPresented: Binding<Bool> {
        Binding {
            pendingHelperAction != nil
        } set: { isPresented in
            if !isPresented {
                pendingHelperAction = nil
            }
        }
    }

    private func perform(_ action: HelperServiceAction) {
        switch action {
        case .register:
            helperService.register()
        case .unregister:
            helperService.unregister()
        }
        pendingHelperAction = nil
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button(agent?.isRunning == true ? "Stop Foreground Polling" : "Start Foreground Polling") {
                if agent?.isRunning == true {
                    agent?.stop()
                } else {
                    agent?.start()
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
    }

    private var historyImportPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Mac Codex History", systemImage: "clock.arrow.circlepath")
                        .font(.headline)
                    Text("Imports local Codex session metadata into your private CloudKit zone: title, workspace, model, and timestamps. Full transcript text stays on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    importCodexHistory()
                } label: {
                    Label("Import Metadata", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .disabled(historyImportState.isImporting)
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
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                historyImportState = .success(sessions.count)
            } catch {
                historyImportState = .failure(error.localizedDescription)
            }
        }
    }

    private var taskTable: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent Tasks")
                .font(.headline)

            Table(store.tasks) {
                TableColumn("Workspace") { task in
                    Text(task.workspaceAlias)
                }
                TableColumn("Status") { task in
                    Text(task.status.title)
                }
                TableColumn("Prompt") { task in
                    Text(task.prompt).lineLimit(1)
                }
            }
        }
    }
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
