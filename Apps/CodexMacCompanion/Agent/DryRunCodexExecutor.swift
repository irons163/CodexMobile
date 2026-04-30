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
    func run(task: CodexTask, event: (String) async throws -> Void) async throws {
        try await event("Received prompt for workspace '\(task.workspaceAlias)'.")
        try await Task.sleep(for: .seconds(1))
        try await event("Dry-run executor is active. No shell commands or file writes were performed.")
        try await Task.sleep(for: .seconds(1))
        try await event("Next integration point: replace DryRunCodexExecutor with a Codex CLI/session runner that uses this approval gate.")
    }
}

@MainActor
struct CodexCLIExecutor {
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

        try await event("Codex CLI mode prepared a restricted helper request for '\(request.workspaceRoot)' with \(configuration.sandboxMode.title) sandbox.")
        throw CodexCLIExecutorError.helperNotRegistered
    }
}

enum CodexCLIExecutorError: Error, LocalizedError {
    case helperNotRegistered

    var errorDescription: String? {
        switch self {
        case .helperNotRegistered:
            "Codex helper is not registered yet. Keep Dry Run enabled until the LaunchAgent/XPC helper is wired."
        }
    }
}
