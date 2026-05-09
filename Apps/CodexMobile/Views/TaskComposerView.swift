import SwiftUI

struct TaskComposerView: View {
    var store: CodexCloudStore
    var localCompanions: [CodexLocalCompanion]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var prompt: String
    @State private var workspaceAlias: String
    @State private var selectedDeviceID: String?
    @State private var localPairingCode = ""
    @State private var isLocalDeviceKeyRegistered = false
    @State private var approvesLocalCodexCLI = false
    @State private var isSubmitting = false
    @State private var submitErrorMessage: String?
    @FocusState private var isPromptFocused: Bool

    init(
        store: CodexCloudStore,
        localCompanions: [CodexLocalCompanion] = [],
        initialWorkspaceAlias: String = "default",
        initialPrompt: String = ""
    ) {
        self.store = store
        self.localCompanions = localCompanions
        _workspaceAlias = State(initialValue: initialWorkspaceAlias.isEmpty ? "default" : initialWorkspaceAlias)
        _prompt = State(initialValue: initialPrompt)
    }

    private var macDevices: [CodexDevice] {
        var devicesByID = Dictionary(
            uniqueKeysWithValues: store.devices
                .filter { $0.role == .macCompanion }
                .map { ($0.id, $0) }
        )

        for localCompanion in localCompanions {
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

    private var selectedMacDevice: CodexDevice? {
        macDevices.first { $0.id == (selectedDeviceID ?? macDevices.first?.id) }
    }

    private var selectedLocalCompanion: CodexLocalCompanion? {
        guard let deviceID = selectedDeviceID ?? macDevices.first?.id else { return nil }
        return localCompanions.first { $0.id == deviceID }
    }

    private var selectedImmediateLocalCompanion: CodexLocalCompanion? {
        guard let selectedLocalCompanion, selectedLocalCompanion.supportsImmediateLocalTasks else { return nil }
        return selectedLocalCompanion
    }

    private var selectedLocalCodexCLICompanion: CodexLocalCompanion? {
        guard let selectedLocalCompanion, selectedLocalCompanion.supportsLocalCLI else { return nil }
        return selectedLocalCompanion
    }

    private var selectedSignedLocalCompanion: CodexLocalCompanion? {
        guard let selectedLocalCompanion,
              selectedLocalCompanion.supportsImmediateLocalTasks || selectedLocalCompanion.supportsLocalCLI else {
            return nil
        }
        return selectedLocalCompanion
    }

    private var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedLocalPairingCode: String {
        CodexLocalNetwork.normalizedPairingCode(localPairingCode)
    }

    private var requiresLocalPairing: Bool {
        usesLocalRelay && !isLocalDeviceKeyRegistered
    }

    private var usesLocalRelay: Bool {
        selectedImmediateLocalCompanion != nil || localCodexCLIApproval != nil
    }

    private var localCodexCLIApproval: CodexLocalTaskApproval? {
        guard let selectedLocalCodexCLICompanion,
              approvesLocalCodexCLI else {
            return nil
        }
        return CodexLocalTaskApproval(
            status: .approved,
            executionMode: .codexCLI,
            sandboxMode: selectedLocalCodexCLICompanion.sandboxMode ?? .readOnly,
            approvedAt: Date()
        )
    }

    private var canSend: Bool {
        !trimmedPrompt.isEmpty
            && !macDevices.isEmpty
            && !isSubmitting
            && (!requiresLocalPairing || normalizedLocalPairingCode.count == CodexLocalNetwork.pairingCodeLength)
    }

    private var submitErrorPresented: Binding<Bool> {
        Binding {
            submitErrorMessage != nil
        } set: { isPresented in
            if !isPresented {
                submitErrorMessage = nil
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    composerHero
                    targetMacCard
                    localPairingCard
                    localCodexCLIApprovalCard
                    workspaceCard
                    promptCard
                    safetyCard
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .background(MobileTheme.screenBackground(colorScheme))
            .navigationTitle("New Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(MobileTheme.screenBackground(colorScheme), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Task not sent", isPresented: submitErrorPresented) {
                Button("OK", role: .cancel) {
                    submitErrorMessage = nil
                }
            } message: {
                Text(submitErrorMessage ?? "The task could not be relayed.")
            }
            .safeAreaInset(edge: .bottom) {
                sendBar
            }
            .task {
                if store.backendMode == .simulatorDemo && prompt.isEmpty {
                    prompt = "Run a simulator demo task and show the dry-run timeline."
                }
                refreshLocalPairingCode()
            }
            .onChange(of: selectedDeviceID) { _, _ in
                approvesLocalCodexCLI = false
                refreshLocalPairingCode()
            }
        }
    }

    private var composerHero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hand off work")
                .font(.caption.weight(.bold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            Text("Tell your Mac what to do next.")
                .font(.system(size: 30, weight: .black, design: .rounded))
                .lineLimit(2)

            Text("Tasks are relayed through CloudKit, then the Mac companion requests approval before running Codex.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.heroGradient(colorScheme, first: .blue, second: .green), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(MobileTheme.hairline(colorScheme))
        }
        .overlay(alignment: .topTrailing) {
            Image(systemName: "paperplane.fill")
                .font(.title2.weight(.bold))
                .foregroundStyle(.blue.opacity(colorScheme == .dark ? 0.38 : 0.28))
                .padding(18)
        }
    }

    @ViewBuilder
    private var targetMacCard: some View {
        ComposerCard(icon: "desktopcomputer", title: "Target Mac", tint: .blue) {
            if macDevices.isEmpty {
                NoMacCompanionView(store: store)
            } else if let selectedMacDevice {
                VStack(alignment: .leading, spacing: 12) {
                    Menu {
                        ForEach(macDevices) { device in
                            Button(device.name) {
                                selectedDeviceID = device.id
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "macbook.and.iphone")
                                .font(.headline)
                                .foregroundStyle(.blue)
                                .frame(width: 38, height: 38)
                                .background(MobileTheme.tintFill(.blue, colorScheme), in: Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                Text(selectedMacDevice.name)
                                    .font(.headline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Seen \(selectedMacDevice.lastSeenAt, style: .relative)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if let selectedLocalCompanion {
                        Label(selectedLocalCompanion.localRelayStatusText, systemImage: "bolt.horizontal.icloud.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(
                                selectedLocalCompanion.supportsImmediateLocalTasks || selectedLocalCompanion.supportsLocalCLI ? .green : .orange
                            )
                    }
                }
            }
        }
    }

    private var workspaceCard: some View {
        ComposerCard(icon: "folder", title: "Workspace", tint: .green) {
            TextField("default", text: $workspaceAlias)
                .font(.headline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(14)
                .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private var localPairingCard: some View {
        if let selectedLocalCompanion = selectedSignedLocalCompanion {
            ComposerCard(icon: isLocalDeviceKeyRegistered ? "checkmark.shield.fill" : "lock.badge.clock", title: "Local Pairing", tint: .green) {
                if isLocalDeviceKeyRegistered {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Paired with this Mac", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)

                        Text("LAN requests will be signed by this device key.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button(role: .destructive) {
                            CodexLocalPairingStore.resetTrust(for: selectedLocalCompanion.id)
                            localPairingCode = ""
                            isLocalDeviceKeyRegistered = false
                        } label: {
                            Label("Reset Pairing", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Enter the 6-digit code shown in the Mac companion window. After the first successful LAN task, this device uses a signed local key instead.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        TextField("000000", text: $localPairingCode)
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .multilineTextAlignment(.center)
                            .padding(14)
                            .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .onChange(of: localPairingCode) { _, newValue in
                                let normalized = CodexLocalNetwork.normalizedPairingCode(newValue)
                                if normalized != newValue {
                                    localPairingCode = normalized
                                }
                            }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var localCodexCLIApprovalCard: some View {
        if let selectedLocalCodexCLICompanion {
            ComposerCard(icon: "terminal", title: "Local Codex CLI", tint: .orange) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $approvesLocalCodexCLI) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Approve local Codex CLI for this task")
                                .font(.subheadline.weight(.semibold))
                            Text("Runs through the Mac helper over signed LAN instead of waiting for CloudKit approval.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)

                    HStack(spacing: 8) {
                        Label(selectedLocalCodexCLICompanion.sandboxMode?.title ?? "Mac sandbox", systemImage: "shield")
                        if !isLocalDeviceKeyRegistered {
                            Label("Pairing required", systemImage: "lock")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var promptCard: some View {
        ComposerCard(icon: "text.bubble", title: "Prompt", tint: .primary) {
            ZStack(alignment: .topLeading) {
                if prompt.isEmpty {
                    Text("Ask Codex to inspect, explain, implement, or run a safe read-only check...")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $prompt)
                    .focused($isPromptFocused)
                    .frame(minHeight: 210)
                    .scrollContentBackground(.hidden)
                    .textInputAutocapitalization(.sentences)
                    .padding(.horizontal, -4)
            }
            .padding(12)
            .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture {
                isPromptFocused = true
            }
        }
    }

    private var safetyCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .font(.headline)
                .foregroundStyle(.orange)
                .frame(width: 30, height: 30)
                .background(MobileTheme.tintFill(.orange, colorScheme), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text("Approval stays on mobile")
                    .font(.footnote.weight(.bold))
                Text("The Mac companion will ask before executor access. You can approve or reject from the task detail screen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(MobileTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(MobileTheme.hairline(colorScheme))
        }
    }

    private var sendBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(sendStatusTitle)
                    .font(.footnote.weight(.bold))
                Text(macDevices.isEmpty ? "Open the Mac companion first." : "\(trimmedPrompt.count) characters")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: submit) {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isSubmitting ? "Sending" : "Send")
                    Image(systemName: "arrow.up.right")
                }
                .font(.headline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSend)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
    }

    private var sendStatusTitle: String {
        if macDevices.isEmpty {
            return "Waiting for Mac"
        }
        if requiresLocalPairing && normalizedLocalPairingCode.count < CodexLocalNetwork.pairingCodeLength {
            return "Pairing code needed"
        }
        if selectedLocalCodexCLICompanion != nil && approvesLocalCodexCLI {
            return "Local CLI approval"
        }
        if selectedImmediateLocalCompanion != nil {
            return "Signed LAN ready"
        }
        if selectedLocalCompanion != nil {
            return "CloudKit approval"
        }
        return "Ready to relay"
    }

    private func submit() {
        guard let targetDeviceID = selectedDeviceID ?? macDevices.first?.id else { return }
        isSubmitting = true
        Task { @MainActor in
            do {
                try await submitTask(targetDeviceID: targetDeviceID)
                dismiss()
            } catch {
                submitErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await store.syncNow()
            }
            isSubmitting = false
        }
    }

    private func submitTask(targetDeviceID: String) async throws {
        let normalizedWorkspace = workspaceAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let localApproval = localCodexCLIApproval
        if let localCompanion = localCompanions.first(where: { $0.id == targetDeviceID }),
           localCompanion.supportsImmediateLocalTasks || localApproval != nil {
            do {
                _ = try await CodexLocalTaskClient().submit(
                    prompt: trimmedPrompt,
                    workspaceAlias: normalizedWorkspace,
                    pairingCode: requiresLocalPairing ? normalizedLocalPairingCode : "",
                    localApproval: localApproval,
                    to: localCompanion,
                    returnAfterFirstSnapshot: localApproval != nil,
                    onStreamError: { message in
                        store.recordLocalNetworkError("Local relay stream failed: \(message)")
                    }
                ) { snapshot in
                    store.applyLocalNetworkSnapshot(snapshot)
                }
                CodexLocalPairingStore.markTrustedKeyRegistered(for: localCompanion.id)
                localPairingCode = ""
                isLocalDeviceKeyRegistered = true
                return
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                store.recordLocalNetworkError("Local relay failed: \(message)")
                if message.localizedCaseInsensitiveContains("pairing")
                    || message.localizedCaseInsensitiveContains("device key")
                    || message.localizedCaseInsensitiveContains("signature") {
                    CodexLocalPairingStore.resetTrust(for: localCompanion.id)
                    localPairingCode = ""
                    isLocalDeviceKeyRegistered = false
                    throw error
                }
                guard store.devices.contains(where: { $0.id == targetDeviceID }) else {
                    throw error
                }
            }
        }

        _ = try await store.createTask(
            prompt: trimmedPrompt,
            targetDeviceID: targetDeviceID,
            workspaceAlias: normalizedWorkspace
        )
    }

    private func refreshLocalPairingCode() {
        guard let selectedLocalCompanion else {
            localPairingCode = ""
            isLocalDeviceKeyRegistered = false
            approvesLocalCodexCLI = false
            return
        }
        isLocalDeviceKeyRegistered = selectedSignedLocalCompanion != nil
            && CodexLocalPairingStore.isTrustedKeyRegistered(for: selectedLocalCompanion.id)
        localPairingCode = CodexLocalPairingStore.code(for: selectedLocalCompanion.id)
    }
}

private struct ComposerCard<Content: View>: View {
    let icon: String
    let title: String
    let tint: Color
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

private struct NoMacCompanionView: View {
    var store: CodexCloudStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .frame(width: 38, height: 38)
                    .background(MobileTheme.tintFill(.orange, colorScheme), in: Circle())

                VStack(alignment: .leading, spacing: 4) {
                    Text("No Mac Companion Online")
                        .font(.headline)
                    Text("Run the macOS companion target on your Mac, then sync again.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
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
        .padding(12)
        .background(MobileTheme.insetBackground(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
