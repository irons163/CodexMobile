import Foundation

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
