import SwiftUI

struct TaskDetailView: View {
    let task: CodexTask
    let events: [CodexTaskEvent]
    let approval: CodexApproval?
    let isSyncing: Bool
    let syncStatusMessage: String?
    let onSyncNow: @MainActor () async -> Void
    let onCancelTask: @MainActor (CodexTask) async -> Void
    let onApprovalResponse: @MainActor (CodexApproval, CodexApprovalStatus) async -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isRespondingToApproval = false
    @State private var isCancellingTask = false
    @State private var isShowingCancelConfirmation = false
    @State private var expandedEventIDs: Set<CodexTaskEvent.ID> = []

    private var relayRoute: TaskRelayRoute {
        TaskRelayRoute(approval: approval, events: events)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                header
                taskControlSection
                approvalSection
                promptCard
                eventTimeline
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .background(MobileTheme.screenBackground(colorScheme))
        .navigationTitle("Task")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MobileTheme.screenBackground(colorScheme), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                TaskSyncToolbarStatus(
                    isSyncing: isSyncing,
                    statusMessage: syncStatusMessage,
                    syncNow: onSyncNow
                )
            }
        }
        .confirmationDialog(
            "Cancel Task?",
            isPresented: $isShowingCancelConfirmation,
            titleVisibility: .visible
        ) {
            Button("Cancel Task", role: .destructive) {
                cancelTask()
            }
        } message: {
            Text(cancelConfirmationMessage)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                StatusBadge(status: task.status)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                    Text(task.updatedAt, style: .relative)
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                Text(relayRoute.title)
                    .font(.system(size: 32, weight: .black, design: .rounded))
                    .lineLimit(2)

                HStack(spacing: 8) {
                    MetaPill(icon: relayRoute.icon, text: relayRoute.pillText)
                    MetaPill(icon: "folder", text: task.workspaceAlias)
                    MetaPill(icon: "desktopcomputer", text: task.targetDeviceID)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileTheme.heroGradient(colorScheme, first: .blue, second: .green), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(MobileTheme.hairline(colorScheme))
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: relayRoute.heroIcon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue.opacity(colorScheme == .dark ? 0.36 : 0.26))
                    .padding(18)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var taskControlSection: some View {
        if task.isMobileCancellable {
            InfoCard(icon: "xmark.circle.fill", title: "Task control", tint: .red) {
                Button(role: .destructive) {
                    isShowingCancelConfirmation = true
                } label: {
                    Label(isCancellingTask ? "Cancelling" : "Cancel Task", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .disabled(isCancellingTask || isRespondingToApproval)
            }
        }
    }

    @ViewBuilder
    private var approvalSection: some View {
        if let approval {
            approvalCard(approval)
        } else if task.status == .needsApproval {
            InfoCard(icon: "hand.raised", title: "Waiting for approval", tint: .orange) {
                Text("The Mac companion is preparing an approval request.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func approvalCard(_ approval: CodexApproval) -> some View {
        InfoCard(icon: "hand.raised.fill", title: "Mac approval", trailing: {
            ApprovalStatusBadge(status: approval.status)
        }, tint: approval.status.tint) {
            VStack(alignment: .leading, spacing: 12) {
                commandSummary(approval)

                HStack(spacing: 10) {
                    MetaPill(icon: "shield", text: "Risk: \(approval.riskLevel.capitalized)")
                    if approval.executionMode == .codexCLI {
                        MetaPill(icon: "terminal", text: approval.sandboxMode.title)
                    }
                }

                if approval.status == .pending && task.status == .needsApproval {
                    HStack(spacing: 10) {
                        Button("Reject", role: .destructive) {
                            respond(to: approval, with: .rejected)
                        }
                        .buttonStyle(.bordered)

                        Button("Approve") {
                            respond(to: approval, with: .approved)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .disabled(isRespondingToApproval)
                } else {
                    Text(approvalSummaryText(approval))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func commandSummary(_ approval: CodexApproval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailRow(label: "Command", value: "codex exec")
            DetailRow(label: "Binary", value: approval.codexPath)
            DetailRow(label: "Workspace", value: approval.workspaceRoot)
            DetailRow(label: "Mode", value: approval.executionMode.title)
        }
        .padding(12)
        .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var promptCard: some View {
        InfoCard(icon: "text.bubble", title: "Prompt", tint: .primary) {
            Text(task.prompt)
                .font(.body)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private var eventTimeline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Timeline", systemImage: "waveform.path.ecg")
                .font(.title3.weight(.bold))
                .padding(.top, 4)

            if events.isEmpty {
                ContentUnavailableView {
                    Label("No Events", systemImage: isSyncing ? "arrow.triangle.2.circlepath" : "clock")
                } description: {
                    Text(isSyncing ? "Checking CloudKit for new task activity..." : "The Mac companion has not written any updates yet.")
                } actions: {
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(MobileTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(events) { event in
                        TimelineEventCard(
                            event: event,
                            isExpanded: expandedEventIDs.contains(event.id),
                            onToggleExpanded: { toggleEvent(event.id) }
                        )
                    }
                }
            }
        }
    }

    private func toggleEvent(_ eventID: CodexTaskEvent.ID) {
        if expandedEventIDs.contains(eventID) {
            expandedEventIDs.remove(eventID)
        } else {
            expandedEventIDs.insert(eventID)
        }
    }

    private func respond(to approval: CodexApproval, with status: CodexApprovalStatus) {
        guard !isRespondingToApproval else { return }
        isRespondingToApproval = true
        Task { @MainActor in
            await onApprovalResponse(approval, status)
            isRespondingToApproval = false
        }
    }

    private func cancelTask() {
        guard task.isMobileCancellable, !isCancellingTask else { return }
        isCancellingTask = true
        Task { @MainActor in
            await onCancelTask(task)
            isCancellingTask = false
        }
    }

    private func approvalSummaryText(_ approval: CodexApproval) -> String {
        if approval.status == .pending {
            return "This task is \(task.status.title.lowercased()), so the pending approval is no longer actionable."
        }
        return "This approval was \(approval.status.title.lowercased())."
    }

    private var cancelConfirmationMessage: String {
        if task.status == .running {
            return relayRoute.runningCancelMessage
        }
        return "This marks the task cancelled before the Mac starts executor access."
    }
}

private enum TaskRelayRoute {
    case localCodexCLI
    case localDryRun
    case cloudKit

    init(approval: CodexApproval?, events: [CodexTaskEvent]) {
        let eventText = events
            .map(\.message)
            .joined(separator: " ")
            .lowercased()

        if eventText.contains("local codex cli")
            || eventText.contains("codex cli over lan") {
            self = .localCodexCLI
        } else if eventText.contains("local network")
            || eventText.contains("signed lan")
            || eventText.contains("over lan") {
            self = .localDryRun
        } else if approval?.executionMode == .codexCLI,
                  approval?.status == .approved,
                  eventText.contains("mobile controller approved local") {
            self = .localCodexCLI
        } else {
            self = .cloudKit
        }
    }

    var title: String {
        switch self {
        case .localCodexCLI:
            "LAN Codex CLI task"
        case .localDryRun:
            "LAN dry-run task"
        case .cloudKit:
            "CloudKit relay task"
        }
    }

    var pillText: String {
        switch self {
        case .localCodexCLI:
            "Signed LAN CLI"
        case .localDryRun:
            "Signed LAN"
        case .cloudKit:
            "CloudKit"
        }
    }

    var icon: String {
        switch self {
        case .localCodexCLI:
            "terminal"
        case .localDryRun:
            "bolt.horizontal.icloud.fill"
        case .cloudKit:
            "icloud"
        }
    }

    var heroIcon: String {
        switch self {
        case .localCodexCLI:
            "terminal.fill"
        case .localDryRun:
            "bolt.horizontal.icloud.fill"
        case .cloudKit:
            "sparkles"
        }
    }

    var runningCancelMessage: String {
        switch self {
        case .localCodexCLI, .localDryRun:
            "This sends a signed LAN cancellation to the Mac, then falls back to CloudKit if needed."
        case .cloudKit:
            "This asks the Mac helper to stop Codex and marks the task cancelled."
        }
    }
}

private struct TaskSyncToolbarStatus: View {
    let isSyncing: Bool
    let statusMessage: String?
    let syncNow: @MainActor () async -> Void
    @State private var isSyncRequestInFlight = false

    private var statusText: String {
        if isSyncing {
            return "Syncing"
        }
        return "Sync"
    }

    var body: some View {
        HStack(spacing: 8) {
            if isSyncing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(statusText)
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel(statusMessage ?? "Syncing task updates")
            }

            Button {
                guard !isSyncRequestInFlight else { return }
                isSyncRequestInFlight = true
                Task { @MainActor in
                    await syncNow()
                    isSyncRequestInFlight = false
                }
            } label: {
                Image(systemName: isSyncRequestInFlight ? "hourglass" : "arrow.clockwise")
            }
            .disabled(isSyncing || isSyncRequestInFlight)
            .help(statusMessage ?? "Sync task updates")
            .accessibilityLabel("Sync task updates")
        }
    }
}

private struct InfoCard<Content: View, Trailing: View>: View {
    var icon: String
    var title: String
    var trailing: () -> Trailing
    var tint: Color
    var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    init(
        icon: String,
        title: String,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
        tint: Color,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.icon = icon
        self.title = title
        self.trailing = trailing
        self.tint = tint
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.headline)
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(MobileTheme.tintFill(tint, colorScheme), in: Circle())
                Text(title)
                    .font(.headline.weight(.bold))
                Spacer(minLength: 8)
                trailing()
            }

            content()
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

private struct DetailRow: View {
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
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MetaPill: View {
    var icon: String
    var text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MobileTheme.pillBackground(colorScheme), in: Capsule())
    }
}

private struct TimelineEventCard: View {
    let event: CodexTaskEvent
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var isLong: Bool {
        event.message.count > 180 || event.message.contains("\n")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Circle()
                    .fill(event.kind.tint)
                    .frame(width: 9, height: 9)
                    .overlay {
                        Circle().stroke(MobileTheme.screenBackground(colorScheme), lineWidth: 2)
                    }
                Rectangle()
                    .fill(event.kind.tint.opacity(0.18))
                    .frame(width: 2)
            }
            .frame(width: 14)
            .padding(.top, 18)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(event.kind.displayTitle)
                        .font(.caption2.weight(.black))
                        .textCase(.uppercase)
                        .foregroundStyle(event.kind.tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(event.kind.tint.opacity(0.12), in: Capsule())

                    Spacer(minLength: 8)

                    Text(event.createdAt, style: .time)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                eventMessage

                if isLong {
                    Button(isExpanded ? "Show less" : "Show full output") {
                        onToggleExpanded()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(event.kind.tint)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(MobileTheme.hairline(colorScheme))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isLong && !isExpanded {
                    onToggleExpanded()
                }
            }
        }
    }

    @ViewBuilder
    private var eventMessage: some View {
        if event.kind == .log || event.message.contains("\n") {
            Text(event.message)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .lineSpacing(3)
                .lineLimit(isExpanded || !isLong ? nil : 2)
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            Text(event.message)
                .font(.subheadline)
                .lineSpacing(2)
                .lineLimit(isExpanded || !isLong ? nil : 2)
                .textSelection(.enabled)
        }
    }
}

private struct ApprovalStatusBadge: View {
    let status: CodexApprovalStatus
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(status.title)
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(status.tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(status.tint.opacity(colorScheme == .dark ? 0.22 : 0.14), in: Capsule())
    }
}

private extension TaskEventKind {
    var displayTitle: String {
        switch self {
        case .status: "Status"
        case .log: "Log"
        case .error: "Error"
        case .approvalRequest: "Approval"
        }
    }

    var tint: Color {
        switch self {
        case .status: .blue
        case .log: .green
        case .error: .red
        case .approvalRequest: .purple
        }
    }
}

private extension CodexApprovalStatus {
    var tint: Color {
        switch self {
        case .pending: .orange
        case .approved: .green
        case .rejected: .red
        }
    }
}

private extension CodexTask {
    var isMobileCancellable: Bool {
        status == .queued || status == .needsApproval || status == .running
    }
}

#if DEBUG
extension TaskDetailView {
    static var sampleHarness: some View {
        NavigationStack {
            TaskDetailView(
                task: sampleTask,
                events: sampleEvents,
                approval: sampleApproval,
                isSyncing: true,
                syncStatusMessage: "Refreshing task activity...",
                onSyncNow: {},
                onCancelTask: { _ in },
                onApprovalResponse: { _, _ in }
            )
        }
    }

    private static var sampleTask: CodexTask {
        let now = Date()
        return CodexTask(
            id: "sample-task",
            targetDeviceID: "55A95F53-294E-4804-AF58-B0B508169A65",
            workspaceAlias: "default",
            prompt: "Refine the Codex Mobile task detail UI and make long CLI output readable on iPhone.",
            status: .done,
            createdAt: now.addingTimeInterval(-193),
            updatedAt: now
        )
    }

    private static var sampleApproval: CodexApproval {
        let now = Date()
        return CodexApproval(
            id: "sample-approval",
            taskID: "sample-task",
            command: "Run `codex exec` at /opt/homebrew/bin/codex in /Users/example/Documents/CodexMobile using Read Only sandbox.",
            riskLevel: "medium",
            status: .approved,
            executionMode: .codexCLI,
            codexPath: "/opt/homebrew/bin/codex",
            workspaceRoot: "/Users/example/Documents/CodexMobile",
            sandboxMode: .readOnly,
            createdAt: now.addingTimeInterval(-160),
            updatedAt: now.addingTimeInterval(-120)
        )
    }

    private static var sampleEvents: [CodexTaskEvent] {
        let now = Date()
        return [
            CodexTaskEvent(
                id: "sample-event-1",
                taskID: "sample-task",
                sequence: 1,
                kind: .status,
                message: "Task queued for Mac companion.",
                createdAt: now.addingTimeInterval(-193)
            ),
            CodexTaskEvent(
                id: "sample-event-2",
                taskID: "sample-task",
                sequence: 2,
                kind: .approvalRequest,
                message: "Mac companion requested approval before executor access.",
                createdAt: now.addingTimeInterval(-150)
            ),
            CodexTaskEvent(
                id: "sample-event-3",
                taskID: "sample-task",
                sequence: 3,
                kind: .status,
                message: "Approval approved on mobile controller.",
                createdAt: now.addingTimeInterval(-118)
            ),
            CodexTaskEvent(
                id: "sample-event-4",
                taskID: "sample-task",
                sequence: 4,
                kind: .log,
                message: """
                Starting codex exec
                workdir: /Users/example/Documents/CodexMobile
                model: gpt-5.5
                provider: openai
                approval: never
                sandbox: read-only
                reasoning effort: xhigh

                user
                Refine the Codex Mobile task detail UI.

                codex
                I will inspect the SwiftUI layout, reduce the oversized monospace blocks, and make timeline updates easier to scan.
                """,
                createdAt: now.addingTimeInterval(-88)
            ),
            CodexTaskEvent(
                id: "sample-event-5",
                taskID: "sample-task",
                sequence: 5,
                kind: .log,
                message: "Codex CLI finished successfully.",
                createdAt: now.addingTimeInterval(-20)
            ),
            CodexTaskEvent(
                id: "sample-event-6",
                taskID: "sample-task",
                sequence: 6,
                kind: .status,
                message: "Status changed to Done.",
                createdAt: now
            )
        ]
    }
}
#endif
