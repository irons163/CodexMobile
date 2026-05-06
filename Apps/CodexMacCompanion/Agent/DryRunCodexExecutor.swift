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

extension CompanionExecutorConfiguration {
    var normalizedCodexPath: String {
        let trimmedPath = codexPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmedPath)
            .standardizedFileURL
            .path
    }

    var normalizedWorkspaceRoot: String {
        let trimmedPath = workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmedPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    func validateForApproval() throws {
        guard executionMode == .codexCLI else { return }
        _ = try helperRequest(taskID: "preflight", prompt: "", timeoutSeconds: 1).validatedWorkspacePath()
    }

    func helperRequest(taskID: String, prompt: String, timeoutSeconds: TimeInterval) -> CodexHelperExecutionRequest {
        CodexHelperExecutionRequest(
            schemaVersion: CodexHelperProtocol.schemaVersion,
            taskID: taskID,
            prompt: prompt,
            codexPath: normalizedCodexPath,
            workspaceRoot: normalizedWorkspaceRoot,
            sandboxMode: sandboxMode.rawValue,
            allowedWorkspaceRoots: [normalizedWorkspaceRoot],
            timeoutSeconds: timeoutSeconds
        )
    }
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
        try await event("Switch this Mac to Codex CLI when you want approved tasks to run through the local helper.")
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
        let request = configuration.helperRequest(
            taskID: task.id,
            prompt: task.prompt,
            timeoutSeconds: CodexHelperProtocol.defaultExecutionTimeoutSeconds
        )
        _ = try request.validatedWorkspacePath()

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
