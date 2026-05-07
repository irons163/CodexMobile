import Foundation
import Observation

@MainActor
@Observable
final class CompanionAgent {
    private static let staleRunningTaskAge = CodexHelperProtocol.staleRunningTaskRecoverySeconds

    private(set) var isRunning = false
    private(set) var lastTick: Date?

    @ObservationIgnored private let store: CodexCloudStore
    @ObservationIgnored private let configurationProvider: @MainActor () -> CompanionExecutorConfiguration
    @ObservationIgnored private let shouldDeferCodexCLIExecution: @MainActor () -> Bool
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private let dryRunExecutor = DryRunCodexExecutor()
    @ObservationIgnored private let cliExecutor = CodexCLIExecutor()

    init(
        store: CodexCloudStore,
        configurationProvider: @escaping @MainActor () -> CompanionExecutorConfiguration = { CompanionExecutorConfiguration() },
        shouldDeferCodexCLIExecution: @escaping @MainActor () -> Bool = { false }
    ) {
        self.store = store
        self.configurationProvider = configurationProvider
        self.shouldDeferCodexCLIExecution = shouldDeferCodexCLIExecution
    }

    func start() {
        guard loopTask == nil else { return }
        isRunning = true
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(30))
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
        await recoverStaleRunningTasks()

        guard let nextTask = store.actionableTasksForCurrentDevice().first else { return }
        await handle(nextTask)
    }

    private func recoverStaleRunningTasks() async {
        let cutoff = Date().addingTimeInterval(-Self.staleRunningTaskAge)
        for task in store.recoverableStaleRunningTasks(olderThan: cutoff) {
            _ = try? await store.appendEvent(
                taskID: task.id,
                kind: .error,
                message: "Mac companion marked this task failed after it was left running with no helper response for more than \(Int(Self.staleRunningTaskAge / 60)) minutes."
            )
            _ = try? await store.updateTaskStatus(taskID: task.id, status: .failed, onlyIfCurrent: [.running])
        }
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
                    _ = try await store.updateTaskStatus(
                        taskID: task.id,
                        status: .needsApproval,
                        onlyIfCurrent: [.queued]
                    )
                } catch {
                    _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: "Could not mark task as awaiting approval: \(error.localizedDescription)")
                }
            }
            return
        case .approved:
            if approval.executionMode == .codexCLI && shouldDeferCodexCLIExecution() {
                return
            }
            await run(task, approval: approval)
        case .rejected:
            await cancel(task)
        }
    }

    private func requestApproval(for task: CodexTask) async {
        do {
            let configuration = configurationProvider()
            try configuration.validateForApproval()
            let approval = try await store.createApprovalRequest(
                taskID: task.id,
                command: approvalCommand(for: task, configuration: configuration),
                riskLevel: riskLevel(for: configuration),
                executionMode: configuration.executionMode,
                codexPath: configuration.normalizedCodexPath,
                workspaceRoot: configuration.normalizedWorkspaceRoot,
                sandboxMode: configuration.sandboxMode
            )
            await handle(task, approval: approval)
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: "Approval request failed: \(error.localizedDescription)")
            _ = try? await store.updateTaskStatus(taskID: task.id, status: .failed, onlyIfCurrent: [.queued])
        }
    }

    private func approvalCommand(for task: CodexTask, configuration: CompanionExecutorConfiguration) -> String {
        switch configuration.executionMode {
        case .dryRun:
            "Run the dry-run executor for workspace alias '\(task.workspaceAlias)'. No shell commands or file writes will be performed."
        case .codexCLI:
            "Run `codex exec` at \(configuration.normalizedCodexPath) in \(configuration.normalizedWorkspaceRoot) using \(configuration.sandboxMode.title) sandbox."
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
            let didStart = try await store.updateTaskStatus(
                taskID: task.id,
                status: .running,
                onlyIfCurrent: [.queued, .needsApproval]
            )
            guard didStart else { return }

            try await store.appendEvent(
                taskID: task.id,
                kind: .log,
                message: "Mac companion started \(approval.executionMode.title) for workspace '\(task.workspaceAlias)'."
            )
            if approval.executionMode == .codexCLI {
                try await store.appendEvent(
                    taskID: task.id,
                    kind: .log,
                    message: "Waiting for Codex helper response. CLI output is written when codex exec returns."
                )
            }

            let cancellationFlag = CodexTaskCancellationFlag()
            let cancellationMonitor = startCancellationMonitor(
                taskID: task.id,
                approval: approval,
                cancellationFlag: cancellationFlag
            )
            let progressReporter = startProgressReporter(task: task, approval: approval)
            defer {
                cancellationMonitor.cancel()
                progressReporter.cancel()
            }

            try await runApprovedExecutor(task: task, approval: approval) { message in
                try await store.appendEvent(taskID: task.id, kind: .log, message: message)
            } shouldCancel: {
                cancellationFlag.isCancelled
            }
            _ = try await store.updateTaskStatus(taskID: task.id, status: .done, onlyIfCurrent: [.running])
        } catch {
            if (try? await store.latestTaskStatus(taskID: task.id)) == .cancelled {
                _ = try? await store.appendEvent(taskID: task.id, kind: .status, message: "Mac companion stopped executor access after mobile cancellation.")
                return
            }

            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: error.localizedDescription)
            _ = try? await store.updateTaskStatus(taskID: task.id, status: .failed, onlyIfCurrent: [.running])
        }
    }

    private func runApprovedExecutor(
        task: CodexTask,
        approval: CodexApproval,
        event: (String) async throws -> Void,
        shouldCancel: () async -> Bool
    ) async throws {
        switch approval.executionMode {
        case .dryRun:
            try await dryRunExecutor.run(task: task, shouldCancel: shouldCancel, event: event)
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

    private func startCancellationMonitor(
        taskID: String,
        approval: CodexApproval,
        cancellationFlag: CodexTaskCancellationFlag
    ) -> Task<Void, Never> {
        Task { @MainActor in
            while !Task.isCancelled && !cancellationFlag.isCancelled {
                do {
                    let status = try await store.latestTaskStatus(taskID: taskID)
                    if status == .cancelled {
                        if approval.executionMode == .codexCLI {
                            let didCancel = (try? await cliExecutor.cancel(taskID: taskID)) ?? false
                            if didCancel {
                                cancellationFlag.cancel()
                                _ = try? await store.appendEvent(taskID: taskID, kind: .status, message: "Cancellation sent to Mac helper.")
                                return
                            }
                        } else {
                            cancellationFlag.cancel()
                            return
                        }
                    } else if status != .running {
                        return
                    }
                } catch {
                    _ = try? await store.appendEvent(taskID: taskID, kind: .error, message: "Cancellation monitor failed: \(error.localizedDescription)")
                }

                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func startProgressReporter(task: CodexTask, approval: CodexApproval) -> Task<Void, Never> {
        Task { @MainActor in
            var heartbeat = 1
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }

                do {
                    guard try await store.latestTaskStatus(taskID: task.id) == .running else { return }
                    _ = try? await store.appendEvent(
                        taskID: task.id,
                        kind: .log,
                        message: "\(approval.executionMode.title) still running for workspace '\(task.workspaceAlias)' (\(heartbeat * 15)s elapsed)."
                    )
                    heartbeat += 1
                } catch {
                    _ = try? await store.appendEvent(
                        taskID: task.id,
                        kind: .error,
                        message: "Progress reporter failed: \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    private func cancel(_ task: CodexTask) async {
        do {
            try await store.appendEvent(taskID: task.id, kind: .status, message: "Approval was rejected on the mobile controller.")
            _ = try await store.updateTaskStatus(
                taskID: task.id,
                status: .cancelled,
                onlyIfCurrent: [.queued, .needsApproval]
            )
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: error.localizedDescription)
        }
    }
}
