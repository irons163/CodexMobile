import Foundation
import Observation

@MainActor
@Observable
final class CompanionAgent {
    private(set) var isRunning = false
    private(set) var lastTick: Date?

    @ObservationIgnored private let store: CodexCloudStore
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private let executor = DryRunCodexExecutor()

    init(store: CodexCloudStore) {
        self.store = store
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
        await store.syncNow()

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
            await run(task)
        case .rejected:
            await cancel(task)
        }
    }

    private func requestApproval(for task: CodexTask) async {
        do {
            let approval = try await store.createApprovalRequest(
                taskID: task.id,
                command: approvalCommand(for: task),
                riskLevel: "medium"
            )
            await handle(task, approval: approval)
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: "Approval request failed: \(error.localizedDescription)")
        }
    }

    private func approvalCommand(for task: CodexTask) -> String {
        "Prepare Codex executor for workspace '\(task.workspaceAlias)' with the submitted prompt."
    }

    private func run(_ task: CodexTask) async {
        do {
            try await store.updateTaskStatus(taskID: task.id, status: .running)
            try await executor.run(task: task) { message in
                try await store.appendEvent(taskID: task.id, kind: .log, message: message)
            }
            try await store.updateTaskStatus(taskID: task.id, status: .done)
        } catch {
            _ = try? await store.appendEvent(taskID: task.id, kind: .error, message: error.localizedDescription)
            try? await store.updateTaskStatus(taskID: task.id, status: .failed)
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
