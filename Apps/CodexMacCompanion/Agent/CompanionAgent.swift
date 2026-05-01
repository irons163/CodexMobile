import Foundation
import Observation

@MainActor
@Observable
final class CompanionAgent {
    private(set) var isRunning = false
    private(set) var lastTick: Date?

    @ObservationIgnored private let store: CodexCloudStore
    @ObservationIgnored private let configurationProvider: @MainActor () -> CompanionExecutorConfiguration
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private let dryRunExecutor = DryRunCodexExecutor()
    @ObservationIgnored private let cliExecutor = CodexCLIExecutor()

    init(
        store: CodexCloudStore,
        configurationProvider: @escaping @MainActor () -> CompanionExecutorConfiguration = { CompanionExecutorConfiguration() }
    ) {
        self.store = store
        self.configurationProvider = configurationProvider
    }

    func start() {
        guard loopTask == nil else { return }
        isRunning = true
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        isRunning = false
    }

    func tick() async {
        lastTick = Date()
        await store.heartbeat()
        await store.syncNow(includeHistory: false)

        guard let nextTask = store.actionableTasksForCurrentDevice().first else { return }
        await handle(nextTask)
    }

    private func handle(_ task: CodexTask) async {
        if let approval = store.approval(for: task.id) {
            await handle(task, approval: approval)
            return
        }

        await requestApproval(for: task)
    }

    private func handle(_ task: CodexTask, approval: CodexApproval) async {
        switch approval.status {
        case .pending:
            if task.status == .queued {
                do {
                    try await store.updateTaskStatus(taskID: task.id, status: .needsApproval)
                } catch {
                    _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: "Could not mark task as awaiting approval: \(error.localizedDescription)")
                }
            }
            return
        case .approved:
            await run(task, approval: approval)
        case .rejected:
            await cancel(task)
        }
    }

    private func requestApproval(for task: CodexTask) async {
        do {
            let configuration = configurationProvider()
            let approval = try await store.createApprovalRequest(
                taskID: task.id,
                command: approvalCommand(for: task, configuration: configuration),
                riskLevel: riskLevel(for: configuration),
                executionMode: configuration.executionMode,
                codexPath: configuration.codexPath,
                workspaceRoot: configuration.workspaceRoot,
                sandboxMode: configuration.sandboxMode
            )
            await handle(task, approval: approval)
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: "Approval request failed: \(error.localizedDescription)")
        }
    }

    private func approvalCommand(for task: CodexTask, configuration: CompanionExecutorConfiguration) -> String {
        switch configuration.executionMode {
        case .dryRun:
            "Run the dry-run executor for workspace alias '\(task.workspaceAlias)'. No shell commands or file writes will be performed."
        case .codexCLI:
            "Run `codex exec` at \(configuration.codexPath) in \(configuration.workspaceRoot) using \(configuration.sandboxMode.title) sandbox."
        }
    }

    private func riskLevel(for configuration: CompanionExecutorConfiguration) -> String {
        switch configuration.executionMode {
        case .dryRun:
            "low"
        case .codexCLI:
            configuration.sandboxMode == .readOnly ? "medium" : "high"
        }
    }

    private func run(_ task: CodexTask, approval: CodexApproval) async {
        do {
            try await store.updateTaskStatus(taskID: task.id, status: .running)
            try await runApprovedExecutor(task: task, approval: approval) { message in
                try await store.appendEvent(taskID: task.id, kind: .log, message: message)
            }
            try await store.updateTaskStatus(taskID: task.id, status: .done)
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: error.localizedDescription)
            try? await store.updateTaskStatus(taskID: task.id, status: .failed)
        }
    }

    private func runApprovedExecutor(
        task: CodexTask,
        approval: CodexApproval,
        event: (String) async throws -> Void
    ) async throws {
        switch approval.executionMode {
        case .dryRun:
            try await dryRunExecutor.run(task: task, event: event)
        case .codexCLI:
            let configuration = CompanionExecutorConfiguration(
                executionMode: .codexCLI,
                codexPath: approval.codexPath.isEmpty ? CompanionExecutorConfiguration.defaultCodexPath : approval.codexPath,
                workspaceRoot: approval.workspaceRoot.isEmpty ? CompanionExecutorConfiguration.defaultWorkspaceRoot : approval.workspaceRoot,
                sandboxMode: approval.sandboxMode
            )
            try await cliExecutor.run(task: task, configuration: configuration, event: event)
        }
    }

    private func cancel(_ task: CodexTask) async {
        do {
            try await store.appendEvent(taskID: task.id, kind: .status, message: "Approval was rejected on the mobile controller.")
            try await store.updateTaskStatus(taskID: task.id, status: .cancelled)
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: error.localizedDescription)
        }
    }
}
