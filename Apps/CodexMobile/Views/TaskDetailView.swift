import SwiftUI

struct TaskDetailView: View {
    let task: CodexTask
    let events: [CodexTaskEvent]
    let approval: CodexApproval?
    let onApprovalResponse: @MainActor (CodexApproval, CodexApprovalStatus) async -> Void

    @State private var isRespondingToApproval = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                approvalSection
                promptCard
                eventTimeline
            }
            .padding()
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle(task.workspaceAlias)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StatusBadge(status: task.status)
                Spacer()
                Text(task.updatedAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("CloudKit relay task")
                .font(.largeTitle.weight(.bold))

            Text("Target: \(task.targetDeviceID)")
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var approvalSection: some View {
        if let approval {
            approvalCard(approval)
        } else if task.status == .needsApproval {
            VStack(alignment: .leading, spacing: 10) {
                Label("Approval", systemImage: "hand.raised")
                    .font(.headline)
                Text("Waiting for the Mac companion to finish writing the approval request.")
                    .foregroundStyle(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private func approvalCard(_ approval: CodexApproval) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Mac Approval Request", systemImage: "hand.raised.fill")
                    .font(.headline)
                Spacer()
                ApprovalStatusBadge(status: approval.status)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Executor access")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(approval.command)
                    .font(.body.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Label("Risk: \(approval.riskLevel.capitalized)", systemImage: "exclamationmark.shield")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)

            if approval.executionMode == .codexCLI {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mode: \(approval.executionMode.title)")
                    Text("Workspace: \(approval.workspaceRoot)")
                    Text("Sandbox: \(approval.sandboxMode.title)")
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }

            if approval.status == .pending {
                HStack {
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
                Text("This approval was \(approval.status.title.lowercased()).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Prompt", systemImage: "text.bubble")
                .font(.headline)
            Text(task.prompt)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var eventTimeline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Timeline", systemImage: "waveform.path.ecg")
                .font(.headline)

            if events.isEmpty {
                ContentUnavailableView("No Events", systemImage: "clock", description: Text("The Mac companion has not written any updates yet."))
            } else {
                ForEach(events) { event in
                    HStack(alignment: .top, spacing: 12) {
                        Circle()
                            .fill(color(for: event.kind))
                            .frame(width: 10, height: 10)
                            .padding(.top, 6)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(event.kind.rawValue)
                                    .font(.caption.weight(.bold))
                                    .textCase(.uppercase)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(event.createdAt, style: .time)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(event.message)
                                .font(.body.monospaced())
                        }
                        .padding()
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }
        }
    }

    private func color(for kind: TaskEventKind) -> Color {
        switch kind {
        case .status: .blue
        case .log: .green
        case .error: .red
        case .approvalRequest: .purple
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
}

private struct ApprovalStatusBadge: View {
    let status: CodexApprovalStatus

    var body: some View {
        Text(status.title)
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(foreground.opacity(0.14), in: Capsule())
    }

    private var foreground: Color {
        switch status {
        case .pending: .orange
        case .approved: .green
        case .rejected: .red
        }
    }
}
