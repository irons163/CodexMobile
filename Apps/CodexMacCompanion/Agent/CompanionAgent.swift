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

        guard let nextTask = store.queuedTasksForCurrentDevice().first else { return }
        await run(nextTask)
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
}
