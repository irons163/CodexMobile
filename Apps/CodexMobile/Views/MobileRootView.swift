import SwiftUI

struct MobileRootView: View {
    var store: CodexCloudStore
    @State private var selectedTaskID: CodexTask.ID?
    @State private var isShowingComposer = false

    private var macCompanions: [CodexDevice] {
        store.devices.filter { $0.role == .macCompanion }
    }

    private var selectedTask: CodexTask? {
        store.tasks.first { $0.id == selectedTaskID } ?? store.tasks.first
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailPane
        }
        .sheet(isPresented: $isShowingComposer) {
            TaskComposerView(store: store)
                .presentationDetents([.large])
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await store.syncNow(includeHistory: false)
            }
        }
        .overlay(alignment: .bottom) {
            if let message = store.lastErrorMessage {
                ErrorToast(message: message)
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selectedTaskID) {
            Section {
                DashboardHeroCard(
                    taskCount: store.tasks.count,
                    historyCount: store.historySessions.count,
                    macCount: macCompanions.count,
                    backendMode: store.backendMode,
                    isSyncing: store.isSyncing
                )
                .listCardRow()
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
                if store.tasks.isEmpty {
                    EmptyTasksCard {
                        isShowingComposer = true
                    }
                    .listCardRow()
                } else {
                    ForEach(store.tasks) { task in
                        TaskRow(task: task)
                            .tag(task.id)
                            .listCardRow()
                    }
                }
            } header: {
                SectionHeader(title: "Tasks", count: store.tasks.count)
            }

            Section {
                if store.historySessions.isEmpty {
                    EmptyHistoryCard()
                        .listCardRow()
                } else {
                    ForEach(store.historySessions) { session in
                        HistorySessionRow(session: session)
                            .listCardRow()
                    }
                }
            } header: {
                SectionHeader(title: "Mac Codex History", count: store.historySessions.count)
            }

            Section {
                if macCompanions.isEmpty {
                    EmptyMacCompanionCard(isSyncing: store.isSyncing) {
                        Task { await store.syncNow() }
                    }
                    .listCardRow()
                } else {
                    ForEach(macCompanions) { device in
                        DeviceRow(device: device)
                            .listCardRow()
                    }
                }
            } header: {
                SectionHeader(title: "Mac Companions", count: macCompanions.count)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Codex Mobile")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Task {
                        if store.backendMode == .simulatorDemo {
                            await store.retryCloudKit()
                        } else {
                            await store.syncNow()
                        }
                    }
                } label: {
                    Label(store.backendMode == .simulatorDemo ? "Retry CloudKit" : "Sync", systemImage: "arrow.clockwise")
                }
                .disabled(store.isSyncing)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    isShowingComposer = true
                } label: {
                    Label("New Task", systemImage: "plus")
                }
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let selectedTask {
            TaskDetailView(
                task: selectedTask,
                events: store.events(for: selectedTask.id),
                approval: store.approval(for: selectedTask.id)
            ) { approval, status in
                await store.respondToApproval(approvalID: approval.id, status: status)
            }
        } else {
            EmptyDetailView {
                isShowingComposer = true
            }
        }
    }
}

private struct DashboardHeroCard: View {
    let taskCount: Int
    let historyCount: Int
    let macCount: Int
    let backendMode: CodexCloudBackendMode
    let isSyncing: Bool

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
                    .background(.white.opacity(0.72), in: Circle())
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    DashboardPill(icon: "terminal", text: "\(taskCount) tasks")
                    DashboardPill(icon: "clock.arrow.circlepath", text: "\(historyCount) history")
                }

                HStack(spacing: 8) {
                    DashboardPill(icon: "desktopcomputer", text: "\(macCount) Macs")
                    DashboardPill(icon: "icloud", text: backendMode.title)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color.blue.opacity(0.14),
                    Color.green.opacity(0.10),
                    Color(.secondarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "sparkles")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.blue.opacity(0.16))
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

private struct SectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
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
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("No Mac history imported", systemImage: "clock.badge.questionmark")
                .font(.headline.weight(.bold))

            Text("Open the macOS companion and run Import Metadata to sync Codex session titles, workspaces, models, and timestamps through CloudKit.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .dashboardCard()
    }
}

private struct HistorySessionRow: View {
    let session: CodexHistorySession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(session.workspaceDisplayName, systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(session.model)
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.blue.opacity(0.12), in: Capsule())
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

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "iphone.and.arrow.forward")
                    .font(.system(size: 46, weight: .semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 86, height: 86)
                    .background(.blue.opacity(0.12), in: Circle())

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

            Text(task.updatedAt, style: .relative)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .dashboardCard()
    }
}

private struct DeviceRow: View {
    let device: CodexDevice

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "macbook.and.iphone")
                .font(.headline)
                .foregroundStyle(.blue)
                .frame(width: 38, height: 38)
                .background(.blue.opacity(0.12), in: Circle())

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

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(.white.opacity(0.72), in: Capsule())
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
        foreground.opacity(0.14)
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
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05))
            }
    }
}
