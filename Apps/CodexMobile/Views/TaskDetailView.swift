import SwiftUI

struct TaskDetailView: View {
    let task: CodexTask
    let events: [CodexTaskEvent]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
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
}
