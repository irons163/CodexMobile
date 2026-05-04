import Foundation

struct CompanionExecutorConfiguration: Equatable {
    static let defaultCodexPath = "/opt/homebrew/bin/codex"
    static let defaultWorkspaceRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/CodexMobile")
        .path

    var executionMode: CodexExecutionMode = .dryRun
    var codexPath: String = defaultCodexPath
    var workspaceRoot: String = defaultWorkspaceRoot
    var sandboxMode: CodexCLISandboxMode = .readOnly
}

@MainActor
struct DryRunCodexExecutor {
    func run(
        task: CodexTask,
        shouldCancel: () async -> Bool,
        event: (String) async throws -> Void
    ) async throws {
        try await throwIfCancelled(shouldCancel)
        try await event("Received prompt for workspace '\(task.workspaceAlias)'.")
        try await Task.sleep(for: .seconds(1))
        try await throwIfCancelled(shouldCancel)
        try await event("Dry-run executor is active. No shell commands or file writes were performed.")
        try await Task.sleep(for: .seconds(1))
        try await throwIfCancelled(shouldCancel)
        try await event("Next integration point: replace DryRunCodexExecutor with a Codex CLI/session runner that uses this approval gate.")
    }

    private func throwIfCancelled(_ shouldCancel: () async -> Bool) async throws {
        if await shouldCancel() {
            throw CodexExecutorCancellationError.cancelled
        }
    }
}

@MainActor
struct CodexCLIExecutor {
    private let helperClient = CodexHelperClient()

    func run(
        task: CodexTask,
        configuration: CompanionExecutorConfiguration,
        event: (String) async throws -> Void
    ) async throws {
        let request = CodexHelperExecutionRequest(
            schemaVersion: CodexHelperProtocol.schemaVersion,
            taskID: task.id,
            prompt: task.prompt,
            codexPath: configuration.codexPath.trimmingCharacters(in: .whitespacesAndNewlines),
            workspaceRoot: configuration.workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines),
            sandboxMode: configuration.sandboxMode.rawValue,
            allowedWorkspaceRoots: [configuration.workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines)],
            timeoutSeconds: 600
        )

        try await event("Sending restricted helper request for '\(request.workspaceRoot)' with \(configuration.sandboxMode.title) sandbox.")
        let helperEvents = try await helperClient.execute(request)

        for helperEvent in helperEvents {
            switch helperEvent.kind {
            case .started, .output, .finished:
                try await event(helperEvent.message)
            case .error:
                throw CodexCLIExecutorError.helperFailed(helperEvent.message)
            }
        }
    }

    func cancel(taskID: String) async throws -> Bool {
        try await helperClient.cancelTask(taskID)
    }
}

enum CodexExecutorCancellationError: Error, LocalizedError {
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cancelled:
            "Task was cancelled from the mobile controller."
        }
    }
}

enum CodexCLIExecutorError: Error, LocalizedError {
    case helperFailed(String)

    var errorDescription: String? {
        switch self {
        case .helperFailed(let message):
            message
        }
    }
}
