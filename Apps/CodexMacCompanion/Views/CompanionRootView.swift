import SwiftUI

struct CompanionRootView: View {
    var store: CodexCloudStore
    @State private var agent: CompanionAgent?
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
                taskTable
                Spacer()
            }
            .padding(28)
        }
        .task {
            if agent == nil {
                let createdAgent = CompanionAgent(store: store) {
                    executorConfiguration
                }
                agent = createdAgent
                createdAgent.start()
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
                    Text("Codex CLI mode now prepares a restricted helper request. The LaunchAgent/XPC bridge still needs to be wired before real execution is enabled.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Dry Run is safest for relay testing. It never launches shell commands or writes files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button(agent?.isRunning == true ? "Stop Polling" : "Start Polling") {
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
