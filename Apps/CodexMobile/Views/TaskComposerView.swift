import SwiftUI

struct TaskComposerView: View {
    var store: CodexCloudStore
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var workspaceAlias = "default"
    @State private var selectedDeviceID: String?
    @State private var isSubmitting = false

    private var macDevices: [CodexDevice] {
        store.devices.filter { $0.role == .macCompanion }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Target Mac") {
                    if macDevices.isEmpty {
                        NoMacCompanionView(store: store)
                    } else {
                        Picker("Device", selection: Binding(get: {
                            selectedDeviceID ?? macDevices.first?.id
                        }, set: { selectedDeviceID = $0 })) {
                            ForEach(macDevices) { device in
                                Text(device.name).tag(Optional(device.id))
                            }
                        }
                    }
                }

                Section("Workspace") {
                    TextField("Alias", text: $workspaceAlias)
                        .textInputAutocapitalization(.never)
                }

                Section("Prompt") {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 180)
                        .textInputAutocapitalization(.sentences)
                }
            }
            .navigationTitle("New Codex Task")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        submit()
                    }
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || macDevices.isEmpty || isSubmitting)
                }
            }
            .task {
                if store.backendMode == .simulatorDemo && prompt.isEmpty {
                    prompt = "Run a simulator demo task and show the dry-run timeline."
                }
            }
        }
    }

    private func submit() {
        guard let targetDeviceID = selectedDeviceID ?? macDevices.first?.id else { return }
        isSubmitting = true
        Task {
            do {
                _ = try await store.createTask(
                    prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                    targetDeviceID: targetDeviceID,
                    workspaceAlias: workspaceAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                dismiss()
            } catch {
                await store.syncNow()
            }
            isSubmitting = false
        }
    }
}

private struct NoMacCompanionView: View {
    var store: CodexCloudStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No Mac Companion Online")
                        .font(.headline)
                    Text("The iOS simulator is only the controller. Run the macOS companion target on your Mac, then sync again.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Checklist")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("1. Run `CodexMacCompanion` on My Mac.")
                Text("2. Keep both targets on the same Signing Team and CloudKit container.")
                Text("3. Use the same iCloud account, then tap Sync Again.")
            }
            .font(.footnote)

            Button {
                Task { await store.syncNow() }
            } label: {
                Label("Sync Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isSyncing)
        }
        .padding(.vertical, 8)
    }
}
