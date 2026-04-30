import SwiftUI

struct MobileRootView: View {
    var store: CodexCloudStore
    @State private var selectedTaskID: CodexTask.ID?
    @State private var isShowingComposer = false

    var selectedTask: CodexTask? {
        store.tasks.first { $0.id == selectedTaskID } ?? store.tasks.first
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedTaskID) {
                if store.backendMode == .simulatorDemo, let message = store.statusMessage {
                    Section("Mode") {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.backendMode.title)
                                    .font(.headline)
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "wrench.and.screwdriver")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("Tasks") {
                    ForEach(store.tasks) { task in
                        TaskRow(task: task)
                            .tag(task.id)
                    }
                }

                Section("Mac Companions") {
                    ForEach(store.devices.filter { $0.role == .macCompanion }) { device in
                        DeviceRow(device: device)
                    }
                }
            }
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
        } detail: {
            if let selectedTask {
                TaskDetailView(
                    task: selectedTask,
                    events: store.events(for: selectedTask.id),
                    approval: store.approval(for: selectedTask.id)
                ) { approval, status in
                    await store.respondToApproval(approvalID: approval.id, status: status)
                }
            } else {
                ContentUnavailableView(
                    "No Tasks Yet",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("Pair a Mac companion, then send a Codex task through CloudKit.")
                )
            }
        }
        .sheet(isPresented: $isShowingComposer) {
            TaskComposerView(store: store)
                .presentationDetents([.large])
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await store.syncNow()
            }
        }
        .overlay(alignment: .bottom) {
            if let message = store.lastErrorMessage {
                Text(message)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.red.gradient, in: Capsule())
                    .padding()
            }
        }
    }
}

private struct TaskRow: View {
    let task: CodexTask

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(task.workspaceAlias)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                StatusBadge(status: task.status)
            }

            Text(task.prompt)
                .font(.headline)
                .lineLimit(2)
        }
        .padding(.vertical, 6)
    }
}

private struct DeviceRow: View {
    let device: CodexDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "macbook.and.iphone")
                .foregroundStyle(.blue)
            VStack(alignment: .leading) {
                Text(device.name)
                Text(device.lastSeenAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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
